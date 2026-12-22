import AppKit
import MCSourceCore

enum VersionFilter: CaseIterable, Identifiable {
    case releases, snapshots, all, downloaded
    var id: Self { self }
    var title: LocalizedStringResource {
        switch self {
        case .releases: "Releases"
        case .snapshots: "Snapshots"
        case .all: "All Versions"
        case .downloaded: "Downloaded"
        }
    }
}

struct VersionKey: Hashable {
    let id: String
    let side: GameSide
}

/// One download at a time: decompiling needs several gigabytes of memory.
struct PrepareJob: Equatable {
    let key: VersionKey
    var progress = PrepareProgress(stage: .metadata, fraction: nil)
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let storage: Storage
    private(set) var versions: [GameVersion] = []
    private(set) var visibleVersions: [GameVersion] = []
    private(set) var ready: Set<String> = []
    private(set) var loadError: String?
    var filter = VersionFilter.releases { didSet { updateVisible() } }
    var query = "" { didSet { updateVisible() } }
    var side = GameSide.client { didSet { refreshReady(); selectionChanged() } }
    var selection: String? { didSet { selectionChanged() } }

    private(set) var project: ProjectModel?
    private(set) var job: PrepareJob?
    private(set) var failures: [VersionKey: String] = [:]

    @ObservationIgnored private var projects: [VersionKey: ProjectModel] = [:]
    @ObservationIgnored private var jobTask: Task<Void, Never>?

    init() {
        storage = ProcessInfo.processInfo.environment["MCSOURCE_HOME"].map { Storage(root: URL(filePath: $0)) } ?? Storage()
    }

    var selectedKey: VersionKey? { selection.map { VersionKey(id: $0, side: side) } }

    func loadVersions() async {
        loadError = nil
        do {
            try FileManager.default.createDirectory(at: storage.root, withIntermediateDirectories: true)
            versions = try await VersionCatalog.load(cache: storage.manifestCache)
        } catch {
            loadError = error.localizedDescription
        }
        refreshReady()
        if selection == nil { selection = visibleVersions.first { ready.contains($0.id) }?.id ?? visibleVersions.first?.id }
    }

    private func refreshReady() {
        ready = storage.readyVersions(side)
        updateVisible()
    }

    private func updateVisible() {
        visibleVersions = versions.filter { version in
            switch filter {
            case .releases where !version.isRelease: false
            case .snapshots where !version.isSnapshot: false
            case .downloaded where !ready.contains(version.id): false
            default: query.isEmpty || version.id.localizedCaseInsensitiveContains(query)
            }
        }
    }

    private func selectionChanged() {
        project?.saveAll()
        guard let key = selectedKey, ready.contains(key.id) else {
            project = nil
            return
        }
        if let known = projects[key] {
            project = known
        } else {
            let created = ProjectModel(title: key.id, workspace: storage.workspace(key.id, key.side))
            projects[key] = created
            project = created
        }
    }

    // MARK: Downloading

    func prepareSelected() {
        guard job == nil, let key = selectedKey, let version = versions.first(where: { $0.id == key.id }) else { return }
        failures[key] = nil
        job = PrepareJob(key: key)
        let preparer = SourcePreparer(storage: storage)
        jobTask = Task {
            do {
                _ = try await Task.detached {
                    try await preparer.prepare(version, side: key.side) { progress in
                        Task { @MainActor in self.report(progress, for: key) }
                    }
                }.cancellable()
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                failures[key] = error.localizedDescription
            }
            job = nil
            refreshReady()
            if selectedKey == key { selectionChanged() }
        }
    }

    /// Updates can arrive out of order and by the thousand; keep only visible steps forward.
    private func report(_ progress: PrepareProgress, for key: VersionKey) {
        guard let current = job, current.key == key else { return }
        let old = current.progress
        if progress.stage.rawValue < old.stage.rawValue { return }
        if progress.stage == old.stage, let new = progress.fraction, let previous = old.fraction, new - previous < 0.005 { return }
        job?.progress = progress
    }

    func cancelJob() { jobTask?.cancel() }

    func delete(_ id: String) {
        let key = VersionKey(id: id, side: side)
        projects[key]?.cancelBuild()
        projects[key] = nil
        if selectedKey == key { project = nil }
        do {
            try storage.workspace(id, side).remove()
        } catch {
            failures[key] = error.localizedDescription
        }
        refreshReady()
        selectionChanged()
    }

    // MARK: Saving to a folder

    private(set) var isExporting = false
    var exportError: String?

    /// Asks for a folder and saves a copy of the version's source there.
    func export(_ id: String) {
        guard ready.contains(id), !isExporting else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Save Here")
        panel.message = String(localized: "Choose where to save the source of Minecraft \(id). A new folder is created there.")
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        projects[VersionKey(id: id, side: side)]?.saveAll()
        let workspace = storage.workspace(id, side)
        let name = "Minecraft \(id) \(side.rawValue) source"
        isExporting = true
        Task {
            do {
                let folder = try await Task.detached { try workspace.export(to: parent, name: name) }.value
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            } catch {
                exportError = error.localizedDescription
            }
            isExporting = false
        }
    }

    func saveAll() { projects.values.forEach { $0.saveAll() } }
}
