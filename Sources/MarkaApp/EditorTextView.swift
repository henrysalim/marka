import AppKit
import MarkaCore

/// Plain-text Markdown editor: a scroll view around EditorTextView, with highlighting and line lookup.
final class EditorView: NSScrollView, NSTextStorageDelegate, NSTextViewDelegate {
    let textView: EditorTextView
    var onScroll: ((Double) -> Void)?
    var onEdit: (() -> Void)?
    /// The document's undo manager. The text view cannot find it by itself while it is out of the
    /// window, which is the case when an image is dropped on the preview.
    var documentUndoManager: (() -> UndoManager?)?

    private let layoutManager = NSLayoutManager()
    private var highlighter = MarkdownHighlighter()
    private var lineStarts: [Int]?
    private var quietUntil = Date.distantPast
    private var highlightQueued = false

    init(storage: NSTextStorage) {
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        textView = EditorTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)

        storage.delegate = self
        textView.delegate = self
        textView.autoresizingMask = .width
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 18, height: 22)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.setAccessibilityLabel("Markdown source")
        textView.updateDragTypeRegistration()

        documentView = textView
        hasVerticalScroller = true
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func font(zoom: Double) -> NSFont { .monospacedSystemFont(ofSize: 13 * zoom, weight: .regular) }

    static func attributes(zoom: Double) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.2
        return [.font: font(zoom: zoom), .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
    }

    func setZoom(_ zoom: Double) {
        let attributes = Self.attributes(zoom: zoom)
        textView.typingAttributes = attributes
        guard let storage = textView.textStorage else { return }
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        queueHighlight()
    }

    // MARK: Edits

    func undoManager(for view: NSTextView) -> UndoManager? { documentUndoManager?() }

    func apply(_ edit: TextEdit) {
        guard textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textView.textStorage?.replaceCharacters(in: edit.range, with: NSAttributedString(string: edit.replacement, attributes: textView.typingAttributes))
        textView.didChangeText()
        textView.setSelectedRange(edit.selection)
        if window != nil { textView.scrollRangeToVisible(edit.selection) }
    }

    func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        lineStarts = nil
        highlighter.invalidate()
        queueHighlight()
        onEdit?()
    }

    // MARK: Highlighting: only what is on screen, as display-only attributes

    private func queueHighlight() {
        guard !highlightQueued else { return }
        highlightQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.highlightQueued = false
            self?.highlightVisible()
        }
    }

    private func highlightVisible() {
        guard window != nil, let container = textView.textContainer else { return }
        var rect = contentView.bounds
        rect.origin.y -= textView.textContainerOrigin.y
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect, in: container)
        let text = textView.string as NSString
        let range = text.lineRange(for: layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        for (span, color) in highlighter.spans(in: text, range: range) {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: span)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        queueHighlight()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        queueHighlight()
    }

    // MARK: Lines

    private func starts() -> [Int] {
        if let lineStarts { return lineStarts }
        let text = textView.string as NSString
        var result = [0], position = 0
        while position < text.length {
            var end = 0, contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))
            if end > contentsEnd { result.append(end) }
            position = end
        }
        lineStarts = result
        return result
    }

    private func lineIndex(at character: Int) -> Int {
        let starts = starts()
        var low = 0, high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= character { low = middle } else { high = middle }
        }
        return low
    }

    private func rect(ofLine line: Int) -> NSRect {
        let starts = starts(), text = textView.string as NSString
        let start = starts[min(max(0, line), starts.count - 1)]
        guard start < text.length else { return layoutManager.extraLineFragmentRect }
        let range = text.lineRange(for: NSRange(location: start, length: 0))
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: textView.textContainer!)
    }

    /// The source line at the top of the view, with a fraction for a partly scrolled line.
    var topLine: Double {
        let y = contentView.bounds.minY - textView.textContainerOrigin.y
        if y <= 0 { return 0 }
        if contentView.bounds.maxY >= textView.frame.maxY - 1 { return Double(starts().count) }
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: y), in: textView.textContainer!)
        let line = lineIndex(at: layoutManager.characterIndexForGlyph(at: glyph))
        let rect = rect(ofLine: line)
        return Double(line) + Double(min(1, max(0, (y - rect.minY) / max(1, rect.height))))
    }

    func scrollToLine(_ line: Double) {
        quietUntil = Date().addingTimeInterval(0.15)
        let rect = rect(ofLine: Int(line))
        let y = line <= 0 ? 0 : rect.minY + rect.height * CGFloat(line - line.rounded(.down)) + textView.textContainerOrigin.y
        let limit = max(0, textView.frame.height - contentView.bounds.height)
        contentView.scroll(to: NSPoint(x: 0, y: min(y, limit)))
        reflectScrolledClipView(contentView)
    }

    @objc private func didScroll() {
        queueHighlight()
        if Date() > quietUntil { onScroll?(topLine) }
    }
}

final class EditorTextView: NSTextView {
    /// Images or Markdown files dropped at (or pasted into) a character position.
    var onDrop: ((DropContent, Int) -> Void)?

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + DropContent.pasteboardTypes
    }

    private var special = false

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        special = DropContent(sender.draggingPasteboard) != nil
        let operation = super.draggingEntered(sender)
        return special ? .copy : operation
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingUpdated(sender)
        return special ? .copy : operation
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        special || super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let content = DropContent(sender.draggingPasteboard) else { return super.performDragOperation(sender) }
        onDrop?(content, characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil)))
        return true
    }

    override func paste(_ sender: Any?) {
        if case .images(let images)? = DropContent(.general, pasting: true) {
            onDrop?(.images(images), selectedRange().location)
        } else {
            pasteAsPlainText(sender)
        }
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable, DropContent(.general, pasting: true) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func insertNewline(_ sender: Any?) {
        if let edit = MarkdownEditing.newline(in: string as NSString, selection: selectedRange()) {
            (enclosingScrollView as? EditorView)?.apply(edit)
        } else {
            super.insertNewline(sender)
        }
    }
}
