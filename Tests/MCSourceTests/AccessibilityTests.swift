import AppKit
import Testing
@testable import MCSource

/// Hiding the line-number ruler from accessibility also hides the text, so VoiceOver could not read the source.
@MainActor @Test func sourceTextIsAccessible() throws {
    let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).java")
    try "class A {}".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: file) }
    let document = try SourceDocument(path: "A.java", file: file, onSave: { _, _ in }, onOpenType: { _ in })
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = document.scrollView
    #expect(document.scrollView.accessibilityChildren()?.contains { $0 as? NSView === document.textView } == true)
}
