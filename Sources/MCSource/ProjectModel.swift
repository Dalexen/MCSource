import AppKit
import MCSourceCore

struct FileNode: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var children: [FileNode]?

    /// Builds the package tree; packages that only contain one other package are shown as one row.
    static func tree(_ paths: [String]) -> [FileNode] { build(paths.map { $0[...] }, prefix: "") }

    private static func build(_ paths: [Substring], prefix: String) -> [FileNode] {
        var folders: [String: [Substring]] = [:]
        var files: [FileNode] = []
        for path in paths {
            if let slash = path.firstIndex(of: "/") {
                folders[String(path[..<slash]), default: []].append(path[path.index(after: slash)...])
            } else {
                files.append(FileNode(id: prefix + path, name: String(path.dropLast(".java".count)), children: nil))
            }
        }
        let packages = folders.sorted { $0.key < $1.key }.map { name, content -> FileNode in
            let children = build(content, prefix: prefix + name + "/")
            if children.count == 1, let only = children[0].children {
                return FileNode(id: children[0].id, name: "\(name).\(children[0].name)", children: only)
            }
            return FileNode(id: prefix + name + "/", name: name, children: children)
        }
        return packages + files.sorted { $0.name < $1.name }
    }
}

enum BuildState: Equatable {
    case idle, running
    case succeeded(jar: URL, summary: String)
    case failed(String)
}

/// Everything about one downloaded version: its files, open tabs, search and builds.
@MainActor @Observable
final class ProjectModel {
    let title: String
    let workspace: Workspace

    private(set) var tree: [FileNode] = []
    private(set) var paths: Set<String> = []
    private(set) var isLoading = true
    private(set) var changed: [String] = []

    private(set) var documents: [SourceDocument] = []
    private(set) var active: SourceDocument?

    private(set) var fileMatches: [String] = []
    private(set) var searchHits: [SearchHit] = []
    private(set) var isSearching = false

    private(set) var buildState = BuildState.idle
    private(set) var diagnostics: [Diagnostic] = []
    private(set) var log: [String] = []
    var showsBuildPanel = false
    var errorMessage: String?

    @ObservationIgnored private var buildTask: Task<Void, Never>?

    init(title: String, workspace: Workspace) {
        self.title = title
        self.workspace = workspace
    }

    /// Reads the folder again, which also picks up edits made in other apps.
    func refresh() async {
        let workspace = workspace
        let (list, tree, changes) = await Task.detached {
            let list = workspace.sourcePaths()
            return (list, FileNode.tree(list), workspace.changes())
        }.value
        paths = Set(list)
        self.tree = tree
        changed = changes.modified.union(changes.deleted).sorted()
        isLoading = false
    }

    // MARK: Files

    func open(_ path: String, line: Int? = nil) {
        guard path.hasSuffix(".java") else { return }
        if let existing = documents.first(where: { $0.path == path }) {
            active = existing
        } else {
            do {
                let document = try SourceDocument(
                    path: path, file: workspace.sources.appending(path: path),
                    onSave: { [weak self] in self?.saved($0, error: $1) },
                    onOpenType: { [weak self] in self?.openType($0, from: path) })
                documents.append(document)
                active = document
            } catch {
                errorMessage = String(localized: "Could not open \(path). \(error.localizedDescription)")
                return
            }
        }
        if let line { active?.reveal(line: line) }
    }

    private func openType(_ type: String, from path: String) {
        guard let document = documents.first(where: { $0.path == path }) else { return }
        if let target = JavaNavigation.file(for: type, from: path, text: document.textView.string, among: paths) {
            open(target)
        } else {
            NSSound.beep()  // a Java or library class: there is no source to show
        }
    }

    func close(_ document: SourceDocument) {
        document.save()
        guard let index = documents.firstIndex(where: { $0 === document }) else { return }
        documents.remove(at: index)
        if active === document { active = documents.isEmpty ? nil : documents[min(index, documents.count - 1)] }
    }

    func activate(_ document: SourceDocument) { active = document }

    func saveAll() { documents.forEach { $0.save() } }

    private func saved(_ path: String, error: Error?) {
        if let error {
            errorMessage = String(localized: "Could not save \(path). \(error.localizedDescription)")
            return
        }
        let isChanged = !FileManager.default.contentsEqual(
            atPath: workspace.sources.appending(path: path).path, andPath: workspace.pristine.appending(path: path).path)
        changed.removeAll { $0 == path }
        if isChanged { changed = (changed + [path]).sorted() }
    }

    func revert(_ path: String) {
        do {
            try workspace.revert(path)
            try documents.first { $0.path == path }?.reload()
            changed.removeAll { $0 == path }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Search

    func filterFiles(_ query: String) async {
        let paths = paths
        let matches = await Task.detached { () -> [String] in
            let query = query.lowercased()
            guard !query.isEmpty else { return [] }
            return paths.compactMap { path -> (Int, String)? in
                let name = (path as NSString).lastPathComponent.dropLast(".java".count).lowercased()
                if name == query { return (0, path) }
                if name.hasPrefix(query) { return (1, path) }
                if name.contains(query) { return (2, path) }
                return path.lowercased().contains(query) ? (3, path) : nil
            }
            .sorted { $0 < $1 }.prefix(300).map(\.1)
        }.value
        if !Task.isCancelled { fileMatches = matches }
    }

    func search(_ query: String) async {
        guard query.count > 1 else {
            searchHits = []
            isSearching = false
            return
        }
        isSearching = true
        try? await Task.sleep(for: .milliseconds(250))
        if Task.isCancelled { return }
        saveAll()
        let hits = await SourceSearch.find(query, in: workspace.sources, paths: paths.sorted())
        if Task.isCancelled { return }
        searchHits = hits
        isSearching = false
    }

    // MARK: Build

    func build(_ mode: BuildMode) {
        guard buildState != .running else { return }
        saveAll()
        buildState = .running
        showsBuildPanel = true
        diagnostics = []
        log = []
        let compiler = SourceCompiler(workspace: workspace)
        buildTask = Task {
            do {
                let report = try await Task.detached {
                    try await compiler.build(mode) { line in
                        Task { @MainActor in self.log.append(line) }
                    }
                }.cancellable()
                diagnostics = report.diagnostics
                if let jar = report.jar {
                    let seconds = Duration.seconds(report.duration).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
                    buildState = .succeeded(jar: jar, summary: report.originalFiles.isEmpty
                        ? String(localized: "Built in \(seconds): \(report.compiledFiles) files compiled")
                        : String(localized: "Built in \(seconds): \(report.compiledFiles) files compiled, \(report.originalFiles.count) kept as original classes"))
                } else {
                    buildState = .failed(String(localized: "Build failed with \(report.diagnostics.count) errors"))
                }
            } catch is CancellationError {
                buildState = .failed(String(localized: "Build cancelled"))
            } catch {
                buildState = .failed(error.localizedDescription)
            }
        }
    }

    func cancelBuild() { buildTask?.cancel() }
}

extension Task where Failure == Error {
    /// Waits for a detached task and passes cancellation on to it.
    func cancellable() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}
