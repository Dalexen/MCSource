import AppKit
import Testing
@testable import MCSource
@testable import MCSourceCore

/// Drives the app's own model and text view: edit, failed build, fix, build, revert, jump to a type.
@MainActor @Test func editBuildRevert() async throws {
    let files = FileManager.default
    let root = URL.temporaryDirectory.appending(path: "MCSource app test \(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    let workspace = Storage(root: root).workspace("test", .client)
    let sources = ["pkg/A.java": "package pkg;\n\npublic class A { B b; }\n", "pkg/B.java": "package pkg;\npublic class B { }\n"]
    try files.createDirectory(at: workspace.pristine.appending(path: "pkg"), withIntermediateDirectories: true)
    for (path, text) in sources { try text.write(to: workspace.pristine.appending(path: path), atomically: true, encoding: .utf8) }
    try files.copyItem(at: workspace.pristine, to: workspace.sources)
    let jdk = try JavaToolchain.best(for: 17), classes = root.appending(path: "c")
    try await ProcessRunner.run(jdk.javac, ["--release", "17", "-d", classes.path] + sources.keys.map { workspace.sources.appending(path: $0).path })
    try await ProcessRunner.run(jdk.jar, ["--create", "--file", workspace.namedJar.path, "-C", classes.path, "."])
    try JSONEncoder().encode(Workspace.Info(javaMajor: 17, classpath: [])).write(to: workspace.infoFile)

    let project = ProjectModel(title: "test", workspace: workspace)
    func finishBuild() async throws {
        for _ in 0..<1200 where project.buildState == .running { try await Task.sleep(for: .milliseconds(50)) }
    }
    await project.refresh()
    #expect(project.paths.count == 2 && project.changed.isEmpty)

    project.open("pkg/A.java")
    let document = try #require(project.active)
    document.textView.insertText("broken", replacementRange: NSRange(location: 13, length: 0))
    project.build(.changes)  // saves first
    try await finishBuild()
    guard case .failed = project.buildState else { Issue.record("expected a failed build"); return }
    #expect(project.changed == ["pkg/A.java"])
    #expect(project.diagnostics.first?.path == "pkg/A.java")

    document.textView.insertText("// fine", replacementRange: NSRange(location: 13, length: 6))
    project.build(.changes)
    try await finishBuild()
    guard case .succeeded(let jar, _) = project.buildState else { Issue.record("\(project.buildState)"); return }
    #expect(files.fileExists(atPath: jar.path))

    project.revert("pkg/A.java")
    #expect(document.textView.string == sources["pkg/A.java"] && project.changed.isEmpty)

    document.textView.onOpenType?("B")  // what Command-click calls
    #expect(project.active?.path == "pkg/B.java" && project.documents.count == 2)
}
