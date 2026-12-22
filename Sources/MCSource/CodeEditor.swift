import AppKit
import SwiftUI

struct CodeEditor: NSViewRepresentable {
    let document: SourceDocument

    /// The document keeps its scroll view between tab switches, so it is placed in a fresh container each time.
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        document.scrollView.frame = container.bounds
        document.scrollView.autoresizingMask = [.width, .height]
        container.addSubview(document.scrollView)
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

final class CodeTextView: NSTextView {
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    var onOpenType: ((String) -> Void)?

    func configure() {
        font = Self.codeFont
        textColor = .labelColor
        backgroundColor = .textBackgroundColor
        isRichText = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
        textContainerInset = NSSize(width: 4, height: 6)
        // Long lines scroll sideways instead of wrapping.
        let unlimited = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        maxSize = unlimited
        isHorizontallyResizable = true
        isVerticallyResizable = true
        autoresizingMask = [.width]
        textContainer?.widthTracksTextView = false
        textContainer?.containerSize = unlimited
        layoutManager?.allowsNonContiguousLayout = true
        setAccessibilityLabel(String(localized: "Source code"))
    }

    /// Command-click on a type name opens the file that declares it.
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
            let word = (string as NSString).substring(with: selectionRange(forProposedRange: NSRange(location: index, length: 0), granularity: .selectByWord))
            if word.first?.isUppercase == true {
                onOpenType?(word)
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        let text = string as NSString
        let line = text.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        let beforeCursor = text.substring(with: NSRange(location: line.location, length: selectedRange().location - line.location))
        insertText("\n" + beforeCursor.prefix { $0 == " " || $0 == "\t" }, replacementRange: selectedRange())
    }

    override func insertTab(_ sender: Any?) {
        insertText("   ", replacementRange: selectedRange())  // Vineflower indents by three spaces
    }
}

final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?
    private var lineStarts = [0]

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: nil, orientation: .verticalRuler)
        clientView = textView
        clipsToBounds = true
        ruleThickness = 44
    }

    required init(coder: NSCoder) { fatalError("LineNumberRuler is only created in code") }

    func textChanged() {
        lineStarts = [0]
        for (index, unit) in (textView?.string ?? "").utf16.enumerated() where unit == 10 { lineStarts.append(index + 1) }
        ruleThickness = CGFloat(max(4, String(lineStarts.count).count)) * 7.5 + 14
        needsDisplay = true
    }

    func range(ofLine line: Int) -> NSRange? {
        guard lineStarts.indices.contains(line - 1), let length = textView?.string.utf16.count else { return nil }
        let start = lineStarts[line - 1]
        let end = line < lineStarts.count ? lineStarts[line] - 1 : length
        return NSRange(location: start, length: end - start)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let visible = layout.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let first = layout.characterIndexForGlyph(at: visible.location)
        let offset = convert(NSPoint.zero, from: textView).y + textView.textContainerOrigin.y

        // Binary search for the line that holds the first visible character.
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lineStarts[middle] <= first { low = middle } else { high = middle - 1 }
        }
        let length = textView.string.utf16.count
        for index in low..<lineStarts.count {
            let fragment: NSRect
            if lineStarts[index] < length {
                fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: lineStarts[index]), effectiveRange: nil)
            } else {
                fragment = layout.extraLineFragmentRect
                if fragment.isEmpty { break }
            }
            let y = fragment.minY + offset
            if y > bounds.maxY { break }
            let label = "\(index + 1)" as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y + (fragment.height - size.height) / 2), withAttributes: attributes)
        }
    }
}
