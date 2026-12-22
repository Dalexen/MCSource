import MCSourceCore
import SwiftUI

struct ProjectView: View {
    @Bindable var project: ProjectModel

    var body: some View {
        HSplitView {
            NavigatorView(project: project)
                .frame(minWidth: 200, idealWidth: 270, maxWidth: 340, maxHeight: .infinity)
            VSplitView {
                EditorArea(project: project)
                    .frame(minWidth: 380, maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
                if project.showsBuildPanel {
                    BuildPanel(project: project)
                        .frame(minHeight: 110, idealHeight: 190, maxHeight: 420)
                }
            }
        }
        .task { await project.refresh() }
        .alert("Something Went Wrong", isPresented: $project.errorMessage.isPresent) {
        } message: {
            Text(project.errorMessage ?? "")
        }
    }
}

extension Optional {
    fileprivate var isPresent: Bool {
        get { self != nil }
        set { if !newValue { self = nil } }
    }
}

// MARK: Navigator

private enum NavigatorTab { case files, search, edited }

struct NavigatorView: View {
    let project: ProjectModel
    @State private var tab = NavigatorTab.files

    var body: some View {
        VStack(spacing: 0) {
            Picker("Navigator", selection: $tab) {
                Text("Files").tag(NavigatorTab.files)
                Text("Search").tag(NavigatorTab.search)
                Text("Edited (\(project.changed.count))").tag(NavigatorTab.edited)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            switch tab {
            case .files: FilesTab(project: project)
            case .search: SearchTab(project: project)
            case .edited: EditedTab(project: project)
            }
        }
    }
}

private struct FilesTab: View {
    let project: ProjectModel
    @State private var query = ""
    @State private var selection: String?

    var body: some View {
        VStack(spacing: 0) {
            TextField("Class name", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding([.horizontal, .bottom], 8)
            if project.isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if query.isEmpty {
                List(project.tree, children: \.children, selection: $selection) { node in
                    Label(node.name, systemImage: node.children == nil ? "doc.text" : "folder")
                        .lineLimit(1)
                }
            } else {
                List(project.fileMatches, id: \.self, selection: $selection) { PathRow(path: $0) }
            }
        }
        .task(id: query) { await project.filterFiles(query) }
        .onChange(of: selection) { if let selection { project.open(selection) } }
    }
}

private struct SearchTab: View {
    let project: ProjectModel
    @State private var query = ""
    @State private var selection: SearchHit.ID?

    var body: some View {
        VStack(spacing: 0) {
            TextField("Text in all files", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 8)
            SearchSummary(count: project.searchHits.count, isSearching: project.isSearching, isActive: query.count > 1)
                .padding(8)
            List(project.searchHits, selection: $selection) { hit in
                VStack(alignment: .leading, spacing: 2) {
                    Text(hit.preview).font(.system(.caption, design: .monospaced)).lineLimit(1)
                    Text("\((hit.path as NSString).lastPathComponent), line \(hit.line)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .help(hit.path)
            }
        }
        .task(id: query) { await project.search(query) }
        .onChange(of: selection) {
            if let hit = project.searchHits.first(where: { $0.id == selection }) { project.open(hit.path, line: hit.line) }
        }
    }
}

private struct SearchSummary: View {
    let count: Int
    let isSearching: Bool
    let isActive: Bool

    var body: some View {
        HStack {
            if isSearching {
                Text("Searching…")
            } else if isActive {
                Text(count >= SourceSearch.limit ? "First \(count) matching lines" : "Matching lines: \(count)")
            } else {
                Text("Type at least two characters")
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct EditedTab: View {
    let project: ProjectModel
    @State private var selection: String?

    var body: some View {
        List(project.changed, id: \.self, selection: $selection) { path in
            PathRow(path: path)
                .contextMenu { Button("Revert to Original") { project.revert(path) } }
        }
        .overlay {
            if project.changed.isEmpty {
                ContentUnavailableView("No Edits", systemImage: "pencil", description: Text("Files you change are listed here."))
            }
        }
        .onChange(of: selection) {
            if let selection, project.paths.contains(selection) { project.open(selection) }
        }
    }
}

private struct PathRow: View {
    let path: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(((path as NSString).lastPathComponent as NSString).deletingPathExtension).lineLimit(1)
            Text((path as NSString).deletingLastPathComponent.replacingOccurrences(of: "/", with: "."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .help(path)
    }
}

// MARK: Editor

struct EditorArea: View {
    let project: ProjectModel

    var body: some View {
        VStack(spacing: 0) {
            if let active = project.active {
                TabStrip(project: project)
                CodeEditor(document: active)
                    .id(active.path)
                    .overlay(alignment: .bottomTrailing) {
                        PathBar(path: active.path, isChanged: project.changed.contains(active.path)) { project.revert(active.path) }
                    }
            } else {
                ContentUnavailableView("No File Open", systemImage: "doc.text", description: Text("Choose a class on the left. Command-click a type name to jump to it."))
            }
        }
    }
}

private struct TabStrip: View {
    let project: ProjectModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                GlassGroup { HStack(spacing: 6) {
                    ForEach(project.documents) { document in
                        FileTab(
                            name: document.name, isActive: project.active === document,
                            isChanged: project.changed.contains(document.path),
                            select: { project.activate(document) }, close: { project.close(document) })
                    }
                } }
                .padding(6)
            }
            .onChange(of: project.active?.path) { _, path in proxy.scrollTo(path) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct FileTab: View {
    let name: String
    let isActive: Bool
    let isChanged: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: select) {
                HStack(spacing: 5) {
                    if isChanged {
                        Circle().fill(.orange).frame(width: 6, height: 6).accessibilityLabel("Edited")
                    }
                    Text(name).lineLimit(1)
                }
                .contentShape(.rect)
            }
            Button("Close \(name)", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassChip(isActive: isActive)
    }
}

private struct PathBar: View {
    let path: String
    let isChanged: Bool
    let revert: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(path).lineLimit(1).truncationMode(.head).textSelection(.enabled)
            if isChanged {
                Button("Revert to Original", action: revert).buttonStyle(.link)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassPanel(in: .capsule)
        .padding(.trailing, 20)
        .padding(.bottom, 20)
        .padding(.leading, 60)
    }
}

// MARK: Build results

struct BuildPanel: View {
    let project: ProjectModel
    @State private var selection: Diagnostic.ID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                BuildStatus(state: project.buildState)
                Spacer()
                if case .succeeded(let jar, _) = project.buildState {
                    Button("Show Jar in Finder") { NSWorkspace.shared.activateFileViewerSelecting([jar]) }
                        .glassButton()
                }
                Button("Close Panel", systemImage: "xmark") { project.showsBuildPanel = false }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
            .padding(8)
            Divider()
            if project.diagnostics.isEmpty {
                ScrollView {
                    Text(project.log.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
            } else {
                List(project.diagnostics, selection: $selection) { item in
                    DiagnosticRow(path: item.path, line: item.line, message: item.message)
                }
            }
        }
        .onChange(of: selection) {
            if let item = project.diagnostics.first(where: { $0.id == selection }) { project.open(item.path, line: item.line) }
        }
    }
}

private struct BuildStatus: View {
    let state: BuildState

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .idle: Text("Not compiled yet")
            case .running:
                ProgressView().controlSize(.small)
                Text("Compiling…")
            case .succeeded(_, let summary):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                Text(summary)
            case .failed(let message):
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityHidden(true)
                Text(message).textSelection(.enabled).lineLimit(4)
            }
        }
    }
}

private struct DiagnosticRow: View {
    let path: String
    let line: Int
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text(message).lineLimit(1)
            Spacer()
            Text("\((path as NSString).lastPathComponent):\(String(line))").foregroundStyle(.secondary)
        }
        .font(.callout)
        .help(path)
    }
}
