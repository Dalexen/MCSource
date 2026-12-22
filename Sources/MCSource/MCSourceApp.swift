import MCSourceCore
import SwiftUI

@main
struct MCSourceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("MCSource", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 520)
        }
        .defaultSize(width: 1240, height: 780)
        .commands { AppCommands(model: model) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when started with `swift run`, outside an app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.saveAll()
        AppModel.shared.cancelJob()
        AppModel.shared.project?.cancelBuild()
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .saveItem) {
            Button("Save") { model.saveAll() }
                .keyboardShortcut("s")
            Button("Save Source to Folder…") { if let id = model.selection { model.export(id) } }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.project == nil || model.isExporting)
            Button("Close File") {
                if let project = model.project, let active = project.active { project.close(active) } else { NSApp.keyWindow?.performClose(nil) }
            }
            .keyboardShortcut("w")
        }
        CommandGroup(after: .textEditing) {
            Button("Find in File…") { find(.showFindInterface) }.keyboardShortcut("f")
            Button("Find Next") { find(.nextMatch) }.keyboardShortcut("g")
            Button("Find Previous") { find(.previousMatch) }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandMenu("Build") {
            Button("Compile Edits") { model.project?.build(.changes) }
                .keyboardShortcut("b")
                .disabled(model.project == nil)
            Button("Compile Everything") { model.project?.build(.everything) }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(model.project == nil)
        }
    }

    private func find(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: sender)
    }
}
