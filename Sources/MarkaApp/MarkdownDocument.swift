import AppKit
import MarkaCore

@objc(MarkdownDocument)
class MarkdownDocument: NSDocument {
    let storage = NSTextStorage()
    private var file = TextFile()
    private var askingAboutChange = false

    private var controller: DocumentWindowController? { windowControllers.first as? DocumentWindowController }

    override class var autosavesInPlace: Bool { true }

    override func makeWindowControllers() {
        addWindowController(DocumentWindowController(storage: storage, mode: fileURL == nil ? .split : .preview))
    }

    // MARK: Reading and writing

    override func read(from data: Data, ofType typeName: String) throws {
        file = try TextFile(data: data)
        storage.setAttributedString(NSAttributedString(string: file.text, attributes: EditorView.attributes(zoom: Zoom.current)))
        controller?.contentReloaded()
    }

    override func data(ofType typeName: String) throws -> Data {
        file.text = storage.string
        return try file.data()
    }

    override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? {
        if let current = fileURL?.pathExtension, !current.isEmpty { return current }
        return "md"
    }

    override var fileURL: URL? {
        didSet {
            guard fileURL?.deletingLastPathComponent() != oldValue?.deletingLastPathComponent() else { return }
            // Relative images resolve against the new folder.
            DispatchQueue.main.async { [weak self] in self?.controller?.scheduleRender() }
        }
    }

    /// Runs `action` with the document's folder, asking the user to save first when there is none yet.
    func withFolder(_ action: @escaping (URL) -> Void) {
        if let fileURL { action(fileURL.deletingLastPathComponent()); return }
        afterSave = action
        save(withDelegate: self, didSave: #selector(document(_:didSave:context:)), contextInfo: nil)
    }
    private var afterSave: ((URL) -> Void)?

    @objc private func document(_ document: NSDocument, didSave: Bool, context: UnsafeMutableRawPointer?) {
        let action = afterSave
        afterSave = nil
        if didSave, let fileURL { action?(fileURL.deletingLastPathComponent()) }
    }

    // MARK: Changes made by other apps

    override func presentedItemDidChange() {
        super.presentedItemDidChange()
        DispatchQueue.main.async { [weak self] in self?.checkForExternalChange() }
    }

    func checkForExternalChange() {
        guard let url = fileURL, !askingAboutChange,
              let modified = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date,
              modified != fileModificationDate,
              let data = try? Data(contentsOf: url), let onDisk = try? TextFile(data: data) else { return }
        if onDisk.text == storage.string {
            fileModificationDate = modified
            return
        }
        if !hasUnautosavedChanges && !isDocumentEdited {
            reload(url)
            return
        }
        guard let window = windowForSheet else { return }
        askingAboutChange = true
        let alert = NSAlert()
        alert.messageText = "“\(displayName ?? url.lastPathComponent)” was changed by another app."
        alert.informativeText = "You also have changes here that are not saved yet. Reloading discards them."
        alert.addButton(withTitle: "Keep My Version")
        alert.addButton(withTitle: "Reload")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.askingAboutChange = false
            if response == .alertSecondButtonReturn { self.reload(url) } else { self.fileModificationDate = modified }
        }
    }

    private func reload(_ url: URL) {
        do { try revert(toContentsOf: url, ofType: fileType ?? "net.daringfireball.markdown") } catch { presentError(error) }
    }

    // MARK: Printing

    override func printDocument(_ sender: Any?) { controller?.printPreview(to: nil) }
}

/// Text size shared by all windows and remembered between launches.
enum Zoom {
    static let changed = Notification.Name("MarkaZoomChanged")
    static var current: Double {
        get { let z = UserDefaults.standard.double(forKey: "zoom"); return z == 0 ? 1 : z }
        set {
            UserDefaults.standard.set(min(3, max(0.5, (newValue * 10).rounded() / 10)), forKey: "zoom")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
}
