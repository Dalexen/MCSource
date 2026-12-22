import AppKit
import MCSourceCore

/// One open file. It owns its text view, so scroll position, selection and undo survive switching tabs.
@MainActor @Observable
final class SourceDocument: NSObject, Identifiable, NSTextViewDelegate {
    let path: String
    let file: URL
    nonisolated var id: String { path }
    var name: String { (path as NSString).lastPathComponent }

    @ObservationIgnored let scrollView = NSScrollView()
    @ObservationIgnored let textView = CodeTextView(usingTextLayoutManager: false)
    @ObservationIgnored private let gutter: LineNumberRuler
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var highlightTask: Task<Void, Never>?
    @ObservationIgnored private var hasUnsavedText = false
    @ObservationIgnored private let onSave: (String, Error?) -> Void

    init(path: String, file: URL, onSave: @escaping (String, Error?) -> Void, onOpenType: @escaping (String) -> Void) throws {
        self.path = path
        self.file = file
        self.onSave = onSave
        gutter = LineNumberRuler(textView: textView)
        super.init()
        let text = try String(contentsOf: file, encoding: .utf8)
        textView.configure()
        textView.onOpenType = onOpenType
        textView.delegate = self
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        show(text)
    }

    func reload() throws {
        saveTask?.cancel()
        hasUnsavedText = false
        show(try String(contentsOf: file, encoding: .utf8))
        textView.undoManager?.removeAllActions()
    }

    private func show(_ text: String) {
        textView.string = text
        gutter.textChanged()
        highlight(after: .zero)
    }

    func textDidChange(_ notification: Notification) {
        gutter.textChanged()
        highlight(after: .milliseconds(120))
        hasUnsavedText = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { self?.save() }
        }
    }

    /// Edits are saved automatically; the original text always stays available through Revert.
    func save() {
        guard hasUnsavedText else { return }
        saveTask?.cancel()
        do {
            try textView.string.write(to: file, atomically: true, encoding: .utf8)
            hasUnsavedText = false
            onSave(path, nil)
        } catch {
            onSave(path, error)
        }
    }

    func reveal(line: Int) {
        guard let range = gutter.range(ofLine: line) else { return }
        textView.setSelectedRange(range)
        // The view may only just have been added to the window, so wait for its first layout.
        Task { @MainActor in
            textView.scrollRangeToVisible(NSRange(location: range.location, length: 0))
            textView.window?.makeFirstResponder(textView)
            textView.showFindIndicator(for: range)
        }
    }

    private func highlight(after delay: Duration) {
        highlightTask?.cancel()
        let text = textView.string
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            if Task.isCancelled { return }
            let spans = await Task.detached { JavaHighlighter.spans(in: text) }.value
            guard !Task.isCancelled, let self, let layout = textView.layoutManager else { return }
            // Temporary attributes only change drawing, so large files are not laid out again.
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: text.utf16.count))
            for span in spans {
                layout.addTemporaryAttribute(.foregroundColor, value: span.token.color, forCharacterRange: span.range)
            }
        }
    }
}

extension JavaToken {
    var color: NSColor {
        switch self {
        case .keyword: .systemPink
        case .type: .systemTeal
        case .string: .systemRed
        case .number: .systemBlue
        case .comment: .secondaryLabelColor
        case .annotation: .systemOrange
        case .method: .systemIndigo
        }
    }
}
