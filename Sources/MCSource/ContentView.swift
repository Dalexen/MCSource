import MCSourceCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            VersionSidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if let project = model.project {
                    ProjectView(project: project).id(ObjectIdentifier(project))
                } else if let key = model.selectedKey {
                    VersionOverview(key: key)
                } else {
                    ContentUnavailableView("Choose a Version", systemImage: "cube", description: Text("Pick a Minecraft version to read its source."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(model.selection.map { "Minecraft \($0)" } ?? "MCSource")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Side", selection: $model.side) {
                    Text("Client").tag(GameSide.client)
                    Text("Server").tag(GameSide.server)
                }
                .pickerStyle(.segmented)
                .help("Show the client's or the server's code")
            }
            if let project = model.project {
                ToolbarItemGroup(placement: .primaryAction) { FileActions(project: project) }
                if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
                ToolbarItemGroup(placement: .primaryAction) { BuildActions(project: project) }
            }
        }
        .alert("Could Not Save the Source", isPresented: $model.exportError.isPresent) {
        } message: {
            Text(model.exportError ?? "")
        }
        .task { await model.loadVersions() }
    }
}

struct FileActions: View {
    let project: ProjectModel
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Save Source to Folder", systemImage: "square.and.arrow.down") { model.export(project.title) }
            .disabled(model.isExporting)
            .help("Save a copy of this version's source to a folder you choose")
        Button("Show in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([project.workspace.sources])
        }
        .help("Show the source folder in Finder")
    }
}

struct BuildActions: View {
    let project: ProjectModel

    var body: some View {
        if project.buildState == .running {
            Button("Stop", systemImage: "stop.fill") { project.cancelBuild() }
                .help("Stop compiling")
        } else {
            Menu {
                Button("Compile Edits") { project.build(.changes) }
                Button("Compile Everything") { project.build(.everything) }
            } label: {
                Label("Compile", systemImage: "hammer.fill")
            } primaryAction: {
                project.build(.changes)
            }
            .help("Compile your edits into a new jar. Hold for more options.")
        }
    }
}

struct VersionSidebar: View {
    @Environment(AppModel.self) private var model
    @State private var pendingDelete: String?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Picker("Show", selection: $model.filter) {
                ForEach(VersionFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            ScrollViewReader { proxy in
                List(selection: $model.selection) {
                    ForEach(model.visibleVersions) { version in
                        VersionRow(
                            id: version.id, released: version.releaseTime, isReady: model.ready.contains(version.id),
                            isWorking: model.job?.key == VersionKey(id: version.id, side: model.side))
                        .contextMenu {
                            if model.ready.contains(version.id) {
                                Button("Save Source to Folder…") { model.export(version.id) }
                                Button("Delete Source…", role: .destructive) { pendingDelete = version.id }
                            }
                        }
                    }
                }
                .overlay { SidebarStatus() }
                // Start at the selected version once the list has arrived.
                .onChange(of: model.versions.isEmpty) { proxy.scrollTo(model.selection) }
            }
        }
        .searchable(text: $model.query, placement: .sidebar, prompt: Text("Version"))
        .confirmationDialog(
            "Delete the source of \(pendingDelete ?? "")?", isPresented: $pendingDelete.isPresent, presenting: pendingDelete
        ) { id in
            Button("Delete", role: .destructive) { model.delete(id) }
        } message: { _ in
            Text("Your edits and compiled jars for this version are deleted too. This cannot be undone.")
        }
    }
}

extension Optional {
    fileprivate var isPresent: Bool {
        get { self != nil }
        set { if !newValue { self = nil } }
    }
}

struct SidebarStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack {
            if let error = model.loadError {
                ContentUnavailableView {
                    Label("No Version List", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await model.loadVersions() } }
                }
            } else if model.versions.isEmpty {
                ProgressView()
            } else if model.visibleVersions.isEmpty {
                Text(model.filter == .downloaded && model.query.isEmpty ? "Nothing downloaded yet" : "No matching versions")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct VersionRow: View {
    let id: String
    let released: Date
    let isReady: Bool
    let isWorking: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(id).lineLimit(1)
                Text(released, format: .dateTime.year().month().day())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isWorking {
                ProgressView().controlSize(.small)
            } else if isReady {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Downloaded")
            }
        }
    }
}

/// Shown for versions that have not been downloaded yet.
struct VersionOverview: View {
    let key: VersionKey
    @Environment(AppModel.self) private var model
    @AppStorage("acceptedMinecraftEULA") private var acceptedEULA = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "shippingbox")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Minecraft \(key.id)").font(.title.bold())
            if let job = model.job, job.key == key {
                PrepareSteps(progress: job.progress)
                Button("Cancel") { model.cancelJob() }.glassButton()
            } else {
                Text("The game is downloaded from Mojang and turned back into Java source on this Mac. This takes a few minutes.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                if let failure = model.failures[key] {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .frame(maxWidth: 520)
                }
                HStack(spacing: 4) {
                    Toggle("I agree to the", isOn: $acceptedEULA)
                    Link("Minecraft EULA", destination: URL(string: "https://www.minecraft.net/en-us/eula")!)
                }
                Button("Download Source") { model.prepareSelected() }
                    .glassButton(prominent: true)
                    .controlSize(.large)
                    .disabled(!acceptedEULA || model.job != nil)
                if let other = model.job {
                    Text("Available once \(other.key.id) is finished.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(40)
    }
}

struct PrepareSteps: View {
    let progress: PrepareProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(PrepareStage.allCases, id: \.self) { stage in
                HStack(spacing: 10) {
                    Image(systemName: symbol(stage))
                        .foregroundStyle(stage.rawValue < progress.stage.rawValue ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                        .frame(width: 18)
                    Text(stage.title)
                        .foregroundStyle(stage.rawValue > progress.stage.rawValue ? .secondary : .primary)
                    Spacer()
                    if stage == progress.stage {
                        if let fraction = progress.fraction {
                            ProgressView(value: fraction).frame(width: 120)
                            Text(fraction, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
        }
        .frame(width: 400)
        .padding(22)
        .glassPanel(in: .rect(cornerRadius: 22))
    }

    private func symbol(_ stage: PrepareStage) -> String {
        if stage.rawValue < progress.stage.rawValue { return "checkmark.circle.fill" }
        return stage == progress.stage ? "circle.dotted" : "circle"
    }
}

extension PrepareStage {
    var title: LocalizedStringResource {
        switch self {
        case .metadata: "Read version details"
        case .game: "Download the game"
        case .libraries: "Collect libraries"
        case .remap: "Apply Mojang's names"
        case .decompile: "Decompile to Java"
        }
    }
}
