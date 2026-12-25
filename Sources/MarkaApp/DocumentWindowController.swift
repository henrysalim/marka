import AppKit
import MarkaCore
import UniformTypeIdentifiers

enum ViewMode: Int {
    case preview = 1, split, editor
}

final class DocumentWindowController: NSWindowController, NSToolbarDelegate, NSMenuItemValidation, NSSplitViewDelegate {
    private let storage: NSTextStorage
    private(set) var mode: ViewMode
    // Created the first time a mode needs them.
    private(set) var editor: EditorView?
    private(set) var preview: PreviewView?

    private let splitView = NSSplitView()
    private var modeControl: NSToolbarItemGroup?
    private var renderTimer: DispatchWorkItem?
    private var renderDelay = 0.15
    private var needsRender = true

    private var markdown: MarkdownDocument? { document as? MarkdownDocument }

    init(storage: NSTextStorage, mode: ViewMode) {
        self.storage = storage
        self.mode = mode
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(1040, visible.width - 80), height: min(800, visible.height - 80)),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.minSize = NSSize(width: 420, height: 300)
        window.tabbingMode = .automatic
        window.center()
        window.setFrameAutosaveName("Document")
        super.init(window: window)
        shouldCascadeWindows = true

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        window.contentView = splitView

        let toolbar = NSToolbar(identifier: "Document")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        NotificationCenter.default.addObserver(self, selector: #selector(applyZoom), name: Zoom.changed, object: nil)
        show(mode)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var document: AnyObject? {
        didSet { if document != nil { renderNow() } }
    }

    // MARK: Modes

    private func ensureEditor() -> EditorView {
        if let editor { return editor }
        let view = EditorView(storage: storage)
        view.setZoom(Zoom.current)
        view.documentUndoManager = { [weak self] in self?.markdown?.undoManager }
        view.onEdit = { [weak self] in self?.scheduleRender() }
        view.onScroll = { [weak self] line in
            guard let self, self.mode == .split else { return }
            self.preview?.scrollToLine(line)
        }
        view.textView.onDrop = { [weak self] content, index in self?.handle(content, at: .character(index)) }
        editor = view
        return view
    }

    private func ensurePreview() -> PreviewView {
        if let preview { return preview }
        let view = PreviewView(frame: NSRect(x: 0, y: 0, width: 700, height: 700))
        view.webView.pageZoom = Zoom.current
        view.onScroll = { [weak self] line in
            guard let self, self.mode == .split else { return }
            self.editor?.scrollToLine(line)
        }
        view.onLink = { [weak self] in self?.follow($0) }
        view.onDrop = { [weak self] content, line in self?.handle(content, at: .afterLine(line)) }
        preview = view
        return view
    }

    private func show(_ mode: ViewMode) {
        self.mode = mode
        let wanted: [NSView] = switch mode {
        case .preview: [ensurePreview()]
        case .split: [ensureEditor(), ensurePreview()]
        case .editor: [ensureEditor()]
        }
        for view in splitView.arrangedSubviews where !wanted.contains(view) { view.removeFromSuperview() }
        for (index, view) in wanted.enumerated() where view.superview == nil { splitView.insertArrangedSubview(view, at: index) }
        splitView.adjustSubviews()
        if wanted.count == 2 { splitView.setPosition(splitView.bounds.width / 2, ofDividerAt: 0) }
        preview?.syncing = mode == .split
        modeControl?.selectedIndex = mode.rawValue - 1
        window?.makeFirstResponder(mode == .preview ? preview?.webView : editor?.textView)
    }

    /// Switches mode and keeps the same part of the document at the top.
    func change(to new: ViewMode) {
        guard new != mode else { return }
        let old = mode
        let move = { (line: Double) in
            self.show(new)
            self.window?.layoutIfNeeded()
            if old == .preview { self.editor?.scrollToLine(line) }
            if new != .editor {
                self.renderNow { if old != .preview { self.preview?.scrollToLine(line) } }
            }
        }
        if old == .preview, let preview { preview.topLine(move) } else { move(editor?.topLine ?? 0) }
    }

    @objc func changeMode(_ sender: Any?) {
        let raw = (sender as? NSMenuItem)?.tag ?? (sender as? NSToolbarItemGroup).map { $0.selectedIndex + 1 }
        if let mode = raw.flatMap(ViewMode.init) { change(to: mode) }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat { 200 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        splitView.bounds.width - 200
    }

    // MARK: Rendering

    func contentReloaded() {
        needsRender = true
        renderNow()
    }

    func scheduleRender() {
        needsRender = true
        renderTimer?.cancel()
        guard mode != .editor else { return }
        let work = DispatchWorkItem { [weak self] in self?.renderNow() }
        renderTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + renderDelay, execute: work)
    }

    /// Renders if the preview is behind the text. `completion` runs either way.
    func renderNow(force: Bool = false, _ completion: (() -> Void)? = nil) {
        renderTimer?.cancel()
        guard document != nil, mode != .editor || force else { completion?(); return }
        guard needsRender else {
            // An earlier render may still be waiting for the page, so queue behind it.
            if let completion { ensurePreview().js("") { _ in completion() } }
            return
        }
        needsRender = false
        let started = Date()
        ensurePreview().render(storage.string, directory: markdown?.fileURL?.deletingLastPathComponent().path) { [weak self] in
            // Large documents get a longer pause so typing stays smooth and the CPU can rest.
            self?.renderDelay = min(1.5, max(0.15, Date().timeIntervalSince(started) * 2))
            completion?()
        }
    }

    // MARK: Links

    private func follow(_ url: URL) {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            NSWorkspace.shared.open(url)
        case LocalFileSchemeHandler.scheme where url.host() == "doc":
            guard let file = LocalFileSchemeHandler.fileURL(for: url), FileManager.default.fileExists(atPath: file.path) else {
                NSSound.beep()
                return
            }
            if DropContent.markdownExtensions.contains(file.pathExtension.lowercased()) {
                open(file)
            } else {
                // Never launch other files straight from a document: it could point at an app or a script.
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        default:
            NSSound.beep()
        }
    }

    private func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }

    // MARK: Images

    enum InsertionPoint {
        case character(Int), afterLine(Int)
    }

    func handle(_ content: DropContent, at point: InsertionPoint) {
        switch content {
        case .documents(let urls):
            urls.forEach(open)
        case .images(let sources):
            var point = point
            ImageSource.resolve(sources) { [weak self] ready in
                self?.markdown?.withFolder { folder in
                    guard let self else { return }
                    self.insert(ready, from: folder, at: point)
                    // Promised files can arrive one by one; the next goes after this one.
                    point = .character(NSMaxRange(self.ensureEditor().textView.selectedRange()))
                }
            }
        }
    }

    private func insert(_ sources: [ImageSource], from folder: URL, at point: InsertionPoint) {
        let importer = ImageImporter(directory: folder)
        var snippets: [String] = []
        for source in sources {
            do { snippets.append(try source.markdown(using: importer)) } catch { presentError(error) }
        }
        guard !snippets.isEmpty else { return }
        let editor = ensureEditor(), text = storage.string as NSString
        switch point {
        case .character(let index):
            let snippet = snippets.joined(separator: "\n")
            let location = min(index, text.length)
            let selected = editor.textView.selectedRange()
            // Pasting replaces the selection; dropping elsewhere leaves it alone.
            let range = selected.location == location ? selected : NSRange(location: location, length: 0)
            editor.apply(TextEdit(range: range, replacement: snippet,
                                  selection: NSRange(location: location + (snippet as NSString).length, length: 0)))
        case .afterLine(let line):
            editor.apply(MarkdownEditing.insertBlock(snippets.joined(separator: "\n\n"), afterLine: line, in: text))
        }
        // This runs from a callback, not an event, and AppKit only closes the undo group (which marks
        // the document edited and starts autosave) when the next event is handled. So send one.
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(event, atStart: false)
        }
    }

    @objc func insertImage(_ sender: Any?) {
        guard let window, let editor else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            let location = editor.textView.selectedRange().location
            DispatchQueue.main.async { self?.handle(.images(panel.urls.map(ImageSource.file)), at: .character(location)) }
        }
    }

    // MARK: Formatting

    private func edit(_ make: (NSString, NSRange) -> TextEdit) {
        guard let editor else { return }
        editor.apply(make(editor.textView.string as NSString, editor.textView.selectedRange()))
    }
    @objc func toggleBoldText(_ sender: Any?) { edit { MarkdownEditing.toggle("**", in: $0, selection: $1) } }
    @objc func toggleItalicText(_ sender: Any?) { edit { MarkdownEditing.toggle("*", in: $0, selection: $1) } }
    @objc func toggleCodeText(_ sender: Any?) { edit { MarkdownEditing.toggle("`", in: $0, selection: $1) } }
    @objc func insertLinkText(_ sender: Any?) { edit { MarkdownEditing.link(in: $0, selection: $1) } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(changeMode(_:)):
            item.state = item.tag == mode.rawValue ? .on : .off
            return true
        case #selector(toggleBoldText(_:)), #selector(toggleItalicText(_:)), #selector(toggleCodeText(_:)),
             #selector(insertLinkText(_:)), #selector(insertImage(_:)):
            return mode != .preview
        default:
            return true
        }
    }

    // MARK: Find

    @objc func showFind(_ sender: Any?) {
        if mode == .preview {
            preview?.showFind()
        } else {
            window?.makeFirstResponder(editor?.textView)
            editor?.textView.performTextFinderAction(sender)
        }
    }
    @objc func findAgain(_ sender: NSMenuItem) {
        if mode == .preview {
            sender.tag == NSTextFinder.Action.nextMatch.rawValue ? preview?.findNext(nil) : preview?.findPrevious(nil)
        } else {
            editor?.textView.performTextFinderAction(sender)
        }
    }

    // MARK: Zoom

    @objc private func applyZoom() {
        editor?.setZoom(Zoom.current)
        preview?.webView.pageZoom = Zoom.current
    }

    // MARK: PDF and printing

    func printPreview(to file: URL?, completion: ((Bool) -> Void)? = nil) {
        guard let window else { return }
        renderNow(force: true) { [weak self] in
            guard let self, let preview = self.preview else { return }
            let info = (self.markdown?.printInfo ?? .shared).copy() as! NSPrintInfo
            info.topMargin = 50; info.bottomMargin = 50; info.leftMargin = 50; info.rightMargin = 50
            info.isHorizontallyCentered = false
            info.isVerticallyCentered = false
            info.horizontalPagination = .fit
            preview.print(info, to: file, window: window, completion: completion)
        }
    }

    @objc func exportPDF(_ sender: Any?) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let name = markdown?.fileURL?.deletingPathExtension().lastPathComponent ?? markdown?.displayName ?? "Untitled"
        panel.nameFieldStringValue = name + ".pdf"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            DispatchQueue.main.async {
                self?.printPreview(to: url) { ok in
                    guard !ok else { return }
                    let alert = NSAlert()
                    alert.messageText = "The PDF could not be created."
                    alert.beginSheetModal(for: window)
                }
            }
        }
    }

    // MARK: Toolbar

    private static let modeItem = NSToolbarItem.Identifier("mode")
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.modeItem] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.modeItem] }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == Self.modeItem else { return nil }
        let labels = ["Preview", "Split", "Editor"]
        let images = zip(["eye", "rectangle.split.2x1", "pencil"], labels).map {
            NSImage(systemSymbolName: $0, accessibilityDescription: $1)!
        }
        let group = NSToolbarItemGroup(itemIdentifier: id, images: images, selectionMode: .selectOne, labels: labels,
                                       target: self, action: #selector(changeMode(_:)))
        for (index, item) in group.subitems.enumerated() { item.toolTip = "\(labels[index]) (⌘\(index + 1))" }
        group.label = "View"
        group.selectedIndex = mode.rawValue - 1
        modeControl = group
        return group
    }
}
