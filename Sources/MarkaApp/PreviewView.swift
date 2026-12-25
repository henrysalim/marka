import AppKit
import WebKit

/// The rendered document: a web view that accepts image drops, plus a find bar.
final class PreviewView: NSView, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, NSSearchFieldDelegate {
    var onScroll: ((Double) -> Void)?
    var onLink: ((URL) -> Void)?
    var onDrop: ((DropContent, _ afterLine: Int) -> Void)?

    let webView: DropWebView
    private var ready = false
    private var latest: (text: String, directory: String)?
    private var waiting: [() -> Void] = []
    private let findField = NSSearchField()
    private let findBar = NSStackView()

    override init(frame: NSRect) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(LocalFileSchemeHandler(), forURLScheme: LocalFileSchemeHandler.scheme)
        config.preferences.shouldPrintBackgrounds = true
        webView = DropWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: config)
        super.init(frame: frame)

        config.userContentController.add(WeakMessageHandler(self), name: "marka")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.underPageBackgroundColor = .textBackgroundColor
        webView.registerForDraggedTypes(DropContent.pasteboardTypes)
        webView.dropHandler = { [weak self] content, point in self?.dropped(content, at: point) }
        webView.dropMoved = { [weak self] point in self?.showDrop(at: point) }

        findField.placeholderString = "Find"
        findField.delegate = self
        findField.sendsSearchStringImmediately = true
        findField.target = self
        findField.action = #selector(findNext(_:))
        let previous = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous match")!,
                                target: self, action: #selector(findPrevious(_:)))
        let next = NSButton(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next match")!,
                            target: self, action: #selector(findNext(_:)))
        let done = NSButton(title: "Done", target: self, action: #selector(closeFind(_:)))
        findBar.setViews([findField, previous, next, done], in: .leading)
        findBar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        findBar.isHidden = true

        let stack = NSStackView(views: [findBar, webView])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            findBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            webView.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        loadPage()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func loadPage() {
        ready = false
        webView.load(URLRequest(url: URL(string: "marka://app/preview.html")!))
    }

    // MARK: Rendering

    func render(_ text: String, directory: String?, completion: (() -> Void)? = nil) {
        latest = (text, directory ?? "")
        guard ready else {  // didFinish renders `latest` first, then runs what is waiting
            if let completion { waiting.append(completion) }
            return
        }
        js("return marka.render(text, dir)", ["text": text, "dir": directory ?? ""]) { _ in completion?() }
    }

    /// Runs a script in the page, or queues it until the page has loaded.
    func js(_ code: String, _ arguments: [String: Any] = [:], then: ((Any?) -> Void)? = nil) {
        guard ready else {
            waiting.append { [weak self] in self?.js(code, arguments, then: then) }
            return
        }
        webView.callAsyncJavaScript(code, arguments: arguments, in: nil, in: .page) { result in
            switch result {
            case .success(let value): then?(value)
            case .failure(let error):
                NSLog("Preview script failed: %@", String(describing: error))
                then?(nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        let callbacks = waiting
        waiting = []
        if let latest {
            js("marka.setSyncing(on)", ["on": syncing])
            render(latest.text, directory: latest.directory) { callbacks.forEach { $0() } }
        } else {
            callbacks.forEach { $0() }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loadPage() }

    // MARK: Scroll sync

    var syncing = false {
        didSet { if syncing != oldValue { js("marka.setSyncing(on)", ["on": syncing]) } }
    }
    private var scrollBusy = false
    private var scrollNext: Double?

    /// Only one scroll is in flight at a time; while it runs, just the newest target is kept.
    func scrollToLine(_ line: Double) {
        guard !scrollBusy else { scrollNext = line; return }
        scrollBusy = true
        js("marka.scrollToLine(line)", ["line": line]) { [weak self] _ in
            guard let self else { return }
            self.scrollBusy = false
            if let next = self.scrollNext { self.scrollNext = nil; self.scrollToLine(next) }
        }
    }

    func topLine(_ then: @escaping (Double) -> Void) {
        js("return marka.topLine()") { then($0 as? Double ?? 0) }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        switch body["type"] as? String {
        case "scroll": if let line = body["line"] as? Double { onScroll?(line) }
        case "link": if let href = body["href"] as? String, let url = URL(string: href) { onLink?(url) }
        default: break
        }
    }

    // MARK: Navigation: the page never leaves preview.html

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.absoluteString == "marka://app/preview.html" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { onLink?(url) }
        return nil
    }

    // MARK: Drops

    private func clientY(_ point: NSPoint) -> Double { Double(point.y / webView.pageZoom) }

    private func showDrop(at point: NSPoint?) {
        if let point { js("marka.showDrop(y)", ["y": clientY(point)]) } else { js("marka.hideDrop()") }
    }

    private func dropped(_ content: DropContent, at point: NSPoint) {
        js("const l = marka.showDrop(y); marka.hideDrop(); return l", ["y": clientY(point)]) { [weak self] line in
            self?.onDrop?(content, line as? Int ?? 0)
        }
    }

    // MARK: Find

    func showFind() {
        findBar.isHidden = false
        window?.makeFirstResponder(findField)
    }

    @objc func findNext(_ sender: Any?) { find(backwards: false) }
    @objc func findPrevious(_ sender: Any?) { find(backwards: true) }

    @objc func closeFind(_ sender: Any?) {
        findBar.isHidden = true
        window?.makeFirstResponder(webView)
    }

    private func find(backwards: Bool) {
        guard !findField.stringValue.isEmpty else { return }
        let options = WKFindConfiguration()
        options.backwards = backwards
        webView.find(findField.stringValue, configuration: options) { if !$0.matchFound { NSSound.beep() } }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        closeFind(nil)
        return true
    }

    // MARK: Printing

    /// Prints with the light theme on paper-sized pages: to `file` when given, else through the print panel.
    func print(_ info: NSPrintInfo, to file: URL?, window: NSWindow, completion: ((Bool) -> Void)? = nil) {
        js("return await marka.setPrinting(true)") { [weak self] _ in
            guard let self else { return }
            if let file {
                info.jobDisposition = .save
                info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
            }
            let operation = self.webView.printOperation(with: info)
            operation.showsPrintPanel = file == nil
            operation.showsProgressPanel = file == nil
            operation.view?.frame = NSRect(origin: .zero, size: info.paperSize)
            self.printDone = completion
            operation.runModal(for: window, delegate: self,
                               didRun: #selector(self.printDidRun(_:success:context:)), contextInfo: nil)
        }
    }
    private var printDone: ((Bool) -> Void)?

    @objc private func printDidRun(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        // AppKit may call this from the thread that did the printing.
        DispatchQueue.main.async {
            self.js("marka.setPrinting(false)")
            self.printDone?(success)
            self.printDone = nil
        }
    }
}

/// WKWebView that takes image and Markdown file drops itself instead of navigating to them.
final class DropWebView: WKWebView {
    var dropHandler: ((DropContent, NSPoint) -> Void)?
    var dropMoved: ((NSPoint?) -> Void)?
    private var accepts = false
    private var lastPoint: NSPoint?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        accepts = DropContent(sender.draggingPasteboard) != nil
        return draggingUpdated(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard accepts else { return [] }
        let point = convert(sender.draggingLocation, from: nil)
        if point != lastPoint { lastPoint = point; dropMoved?(point) }
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { endDrag() }
    override func draggingEnded(_ sender: NSDraggingInfo) { endDrag() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { accepts }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let content = DropContent(sender.draggingPasteboard) else { return false }
        dropHandler?(content, convert(sender.draggingLocation, from: nil))
        return true
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) {}

    private func endDrag() {
        lastPoint = nil
        dropMoved?(nil)
    }
}

/// WKUserContentController retains its handlers; this breaks the cycle.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
