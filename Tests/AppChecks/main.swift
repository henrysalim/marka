// Drives the real document, window, editor and web view. Needs a debug build (for @testable).
// Usage: swift run AppChecks [folder for screenshots and the PDF]
import AppKit
import PDFKit
import WebKit
@testable import MarkaApp
@testable import MarkaCore

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
LocalFileSchemeHandler.webRoot = root.appendingPathComponent("Resources/web")
let output = CommandLine.arguments.count > 1 ? URL(fileURLWithPath: CommandLine.arguments[1]) : FileManager.default.temporaryDirectory
var failures = 0, checks = 0

func check(_ name: String, _ ok: Bool, _ detail: Any = "") {
    checks += 1
    if !ok { failures += 1 }
    print(ok ? "ok   \(name)" : "FAIL \(name): \(detail)")
}
func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

/// Lets queued main-thread work, such as highlighting, run inside the measured time.
func spin() { RunLoop.main.run(until: Date()) }

final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingLocation = NSPoint.zero
    weak var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

/// Saves to `target` where a real document would show the save panel.
final class DirectSaveDocument: MarkdownDocument {
    var target: URL!
    override func save(withDelegate delegate: Any?, didSave selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        save(to: target, ofType: fileType!, for: .saveAsOperation) { error in
            typealias DidSave = @convention(c) (AnyObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
            let object = delegate as AnyObject
            unsafeBitCast(object.method(for: selector!), to: DidSave.self)(object, selector!, self, error == nil, contextInfo)
        }
    }
}

@MainActor extension DocumentWindowController {
    func js(_ code: String) async -> Any? {
        await withCheckedContinuation { c in preview!.js(code) { c.resume(returning: $0) } }
    }
    func render() async {
        await withCheckedContinuation { c in renderNow { c.resume() } }
        _ = await js("return await marka.settle()")
    }
    func snapshot(_ name: String) async {
        guard let image = try? await preview!.webView.takeSnapshot(configuration: nil), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: output.appendingPathComponent(name))
    }
    func drop(_ files: [URL], on view: NSView, at point: NSPoint) async -> Bool {
        let drag = FakeDrag()
        var wrote = false
        for _ in 0..<5 where !wrote {  // the pasteboard server sometimes refuses a write when it is busy
            drag.draggingPasteboard.clearContents()
            wrote = drag.draggingPasteboard.writeObjects(files as [NSURL])
            if !wrote { await pause(0.1) }
        }
        drag.draggingLocation = view.convert(point, to: nil)
        let entered = view.draggingEntered(drag), updated = view.draggingUpdated(drag), prepared = view.prepareForDragOperation(drag)
        let ok = entered == .copy && updated == .copy && prepared && view.performDragOperation(drag)
        if !ok { print("     drop refused: wrote \(wrote) entered \(entered) updated \(updated) prepared \(prepared) types \(drag.draggingPasteboard.types ?? [])") }
        view.concludeDragOperation(drag)
        await pause(0.6)
        return ok
    }
}

@MainActor func open(_ url: URL) async throws -> (MarkdownDocument, DocumentWindowController) {
    let document = MarkdownDocument()
    document.fileURL = url
    document.fileType = "net.daringfireball.markdown"
    document.fileModificationDate = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    try document.read(from: Data(contentsOf: url), ofType: document.fileType!)
    NSDocumentController.shared.addDocument(document)
    document.makeWindowControllers()
    let controller = document.windowControllers[0] as! DocumentWindowController
    controller.window!.orderBack(nil)
    await controller.render()
    return (document, controller)
}

@MainActor func run() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("marka-checks-\(UUID().uuidString)")
    try FileManager.default.copyItem(at: root.appendingPathComponent("samples"), to: folder)
    let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("marka-images-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    let outside = elsewhere.appendingPathComponent("Screen Shot (1).png")
    try FileManager.default.copyItem(at: folder.appendingPathComponent("assets/ikon marka.png"), to: outside)
    // Different bytes from the sample image but still a valid PNG.
    try (Data(contentsOf: outside) + Data([0])).write(to: outside)

    // --- Rendering
    let demo = folder.appendingPathComponent("demo.md")
    let (document, c) = try await open(demo)
    check("opens in preview without creating the editor", c.mode == .preview && c.editor == nil)
    func count(_ selector: String) async -> Int { await c.js("return document.querySelectorAll('\(selector)').length") as? Int ?? -1 }
    check("math", await count(".katex") == 2, await count(".katex"))
    check("prices are not math", (await c.js("return document.body.textContent.includes('Harga $5 dan $10')")) as? Bool == true)
    check("mermaid", await count(".marka-mermaid svg") == 1, await c.js("return document.querySelector('.marka-mermaid').textContent") ?? "")
    check("code colors", await count("code .hljs-keyword") > 0)
    check("tasks, table, footnote, alert", await [count(".task-list-item-checkbox"), count("table"), count(".footnotes li"), count(".marka-tip")] == [3, 1, 1, 1])
    check("Markdown inside <details>", await count("details strong") == 1)
    check("relative image with a space", (await c.js("return document.images[0].naturalWidth")) as? Int == 256, await c.js("return document.images[0].src") ?? "")
    check("anchor link", (await c.js("marka.goTo('#rumus'); const y = scrollY; scrollTo(0,0); return y")) as? Double ?? 0 > 100)
    c.window!.appearance = NSAppearance(named: .aqua); await pause(0.3); _ = await c.js("return await marka.settle()")
    await c.snapshot("light.png")
    c.window!.appearance = NSAppearance(named: .darkAqua); await pause(0.3); _ = await c.js("return await marka.settle()")
    await c.snapshot("dark.png")
    let body = await c.js("return getComputedStyle(document.documentElement).backgroundColor") as? String
    check("follows dark mode", body == "rgb(30, 30, 30)", body ?? "")

    // --- PDF, made while the app is dark
    let pdf = output.appendingPathComponent("demo.pdf")
    try? FileManager.default.removeItem(at: pdf)
    let printed: Bool = await withCheckedContinuation { k in c.printPreview(to: pdf) { k.resume(returning: $0) } }
    let pages = PDFDocument(url: pdf)
    check("PDF export", printed && (pages?.pageCount ?? 0) >= 2, "\(printed) \(pages?.pageCount ?? 0) pages")
    check("PDF has text on paper-sized pages", pages?.string?.contains("Demo Marka") == true && pages?.page(at: 0)?.bounds(for: .mediaBox).width ?? 9999 < 700)
    c.window!.appearance = nil

    // --- Dropping on the preview while no editor exists yet
    let y = await c.js("const r = document.querySelector('h2').getBoundingClientRect(); return r.top - 4") as! Double
    check("preview accepts an image", await c.drop([outside], on: c.preview!.webView, at: NSPoint(x: 200, y: y)))
    let snippet = "![Screen Shot (1)](assets/Screen%20Shot%20%281%29.png)"
    check("image inserted before the heading", document.storage.string.contains("\n\n\(snippet)\n\n## Daftar"), document.storage.string.prefix(500))
    check("image copied", FileManager.default.contentsEqual(atPath: outside.path, andPath: folder.appendingPathComponent("assets/Screen Shot (1).png").path))
    await c.render()
    check("dropped image shows", (await c.js("return [...document.images].every(i => i.naturalWidth > 0) && document.images.length")) as? Int == 2)
    check("drop marks the document edited or already saved", document.isDocumentEdited || (try? String(contentsOf: demo, encoding: .utf8))?.contains(snippet) == true, "edited \(document.isDocumentEdited), unsaved \(document.hasUnautosavedChanges)")
    document.undoManager?.undo()
    check("drop can be undone", !document.storage.string.contains(snippet))

    // --- Modes, live preview, dropping on the editor
    c.change(to: .split); await pause(0.6)
    check("split shows both", c.editor?.superview != nil && c.preview?.superview != nil)
    let editor = c.editor!
    let wanted: Set<NSPasteboard.PasteboardType> = [.fileURL, .png, .tiff]
    check("both sides are registered for file and image drags", wanted.isSubset(of: editor.textView.registeredDraggedTypes)
        && wanted.isSubset(of: c.preview!.webView.registeredDraggedTypes), editor.textView.registeredDraggedTypes)
    editor.textView.setSelectedRange(NSRange(location: document.storage.length, length: 0))
    editor.textView.insertText("\nBaris baru langsung tampil.\n", replacementRange: editor.textView.selectedRange())
    await pause(0.8)
    check("typing updates the preview", (await c.js("return document.body.textContent.includes('Baris baru langsung tampil.')")) as? Bool == true)
    let target = (document.storage.string as NSString).range(of: "## Kode").location
    editor.textView.scrollRangeToVisible(NSRange(location: target, length: 7)); await pause(0.2)
    var rect = editor.textView.firstRect(forCharacterRange: NSRange(location: target, length: 0), actualRange: nil)
    rect = editor.textView.convert(c.window!.convertFromScreen(rect), from: nil)
    check("editor accepts an image", await c.drop([outside], on: editor.textView, at: NSPoint(x: rect.minX + 1, y: rect.midY)))
    check("image inserted at the drop point, file reused", document.storage.string.contains(snippet + "## Kode")
        && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("assets/Screen Shot (1)-1.png").path))
    document.undoManager?.undo()

    // --- Pasteboard contents
    let board = NSPasteboard.withUniqueName()
    let png = try Data(contentsOf: outside)
    board.setData(png, forType: .png)
    if case .images(let i)? = DropContent(board, pasting: true) {
        c.handle(.images(i), at: .character(0)); await pause(0.3)
        check("pasted screenshot becomes a file", document.storage.string.range(of: #"^!\[image-\d{8}-\d{6}\]\(assets/image-\d{8}-\d{6}\.png\)"#, options: .regularExpression) != nil, document.storage.string.prefix(80))
        document.undoManager?.undo()
    } else { check("pasted screenshot is recognized", false) }
    board.clearContents(); board.setString("A1\tB1", forType: .string); board.setData(png, forType: .png)
    check("text wins over a picture of it", DropContent(board, pasting: true) == nil)

    // --- Scroll sync, both directions
    let long = folder.appendingPathComponent("long.md")
    var text = ""
    for i in 1...1250 { text += "## Bagian \(i)\n\nParagraf \(i) dengan **tebal** dan `kode`.\n\n- satu\n- dua\n\n\n" }
    try text.write(to: long, atomically: true, encoding: .utf8)
    var start = Date()
    let (big, b) = try await open(long)
    print("     10,000 lines: open + render \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    b.change(to: .split); await pause(0.8)
    b.editor!.textView.scrollRangeToVisible((text as NSString).range(of: "## Bagian 700\n")); await pause(0.6)
    var difference = b.editor!.topLine - (await b.js("return marka.topLine()") as! Double)
    check("preview follows the editor", abs(difference) < 2 && b.editor!.topLine > 5000, "\(b.editor!.topLine) \(difference)")
    _ = await b.js("scrollTo(0, 5000)"); await pause(0.6)
    difference = b.editor!.topLine - (await b.js("return marka.topLine()") as! Double)
    check("editor follows the preview", abs(difference) < 2 && b.editor!.topLine < 5000, "\(b.editor!.topLine) \(difference)")

    // --- Typing in the large file
    var worst = 0.0
    for i in 0..<20 {
        start = Date()
        b.editor!.textView.insertText("x", replacementRange: NSRange(location: 40000 + i, length: 0))
        spin()
        worst = max(worst, Date().timeIntervalSince(start))
    }
    print("     10,000 lines: slowest of 20 keystrokes \(Int(worst * 1000)) ms on the main thread")
    check("typing in a large file stays smooth", worst < 0.05, worst)
    await pause(1.5)
    let work = await b.js("const s = performance.now(); const r = marka.render(text, dir); return [r.replaced, performance.now() - s]".replacingOccurrences(of: "text, dir", with: "'\(big.storage.string.replacingOccurrences(of: "\n", with: "\\n"))x', '\(folder.path)'")) as? [Double] ?? []
    print("     10,000 lines: re-render replaced \(work.first ?? -1) blocks in \(Int(work.last ?? -1)) ms")
    check("an edit replaces only the changed blocks", (work.first ?? 99) <= 2)

    // --- Changes made by another app
    let outsideEdit = folder.appendingPathComponent("extern.md")
    try "# Satu\n".write(to: outsideEdit, atomically: true, encoding: .utf8)
    let (extern, e) = try await open(outsideEdit)
    try await Task.sleep(nanoseconds: 1_100_000_000)
    try "# Dua\n".write(to: outsideEdit, atomically: true, encoding: .utf8)
    extern.checkForExternalChange(); await pause(0.4)
    let shown = await e.js("return document.body.textContent.trim()") as? String
    check("reloads an external change", extern.storage.string == "# Dua\n" && shown == "Dua", shown ?? "")

    // --- Saving
    e.change(to: .editor); await pause(0.3)
    e.editor!.textView.insertText("isi é\n", replacementRange: NSRange(location: 6, length: 0))
    let saved: Error? = await withCheckedContinuation { k in extern.save(to: outsideEdit, ofType: extern.fileType!, for: .saveOperation) { k.resume(returning: $0) } }
    check("saves", saved == nil && (try? String(contentsOf: outsideEdit, encoding: .utf8)) == "# Dua\nisi é\n", saved ?? "")

    // --- Dropping on a document that was never saved
    let fresh = MarkdownDocument()
    fresh.fileType = "net.daringfireball.markdown"
    NSDocumentController.shared.addDocument(fresh)
    fresh.makeWindowControllers()
    let f = fresh.windowControllers[0] as! DocumentWindowController
    f.window!.orderBack(nil)
    check("new documents open in split view", f.mode == .split)
    let accepted = await f.drop([outside], on: f.editor!.textView, at: NSPoint(x: 30, y: 30))
    await pause(1)
    let panel = f.window!.attachedSheet as? NSSavePanel
    check("asks where to save before importing", accepted && panel != nil && fresh.storage.length == 0)
    if let panel { f.window!.endSheet(panel, returnCode: .cancel) }
    await pause(0.4)
    check("cancelling leaves the document alone", fresh.storage.length == 0)

    // The save panel runs in another process and cannot be clicked from here, so save directly.
    let home = folder.appendingPathComponent("baru")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let direct = DirectSaveDocument()
    direct.fileType = fresh.fileType
    direct.target = home.appendingPathComponent("baru.md")
    NSDocumentController.shared.addDocument(direct)
    direct.makeWindowControllers()
    let d = direct.windowControllers[0] as! DocumentWindowController
    d.window!.orderBack(nil)
    _ = await d.drop([outside], on: d.editor!.textView, at: NSPoint(x: 30, y: 30))
    await pause(0.5)
    check("imports next to the newly saved file", direct.storage.string == snippet
        && FileManager.default.fileExists(atPath: home.appendingPathComponent("assets/Screen Shot (1).png").path), "\(direct.fileURL?.path ?? "unsaved") \(direct.storage.string)")

    // --- Hostile document
    let secret = folder.appendingPathComponent("secret.txt")
    try "rahasia".write(to: secret, atomically: true, encoding: .utf8)
    let bad = folder.appendingPathComponent("bad.md")
    try """
    <script>window.pwned = 1</script>
    <img src=x onerror="window.pwned = 2">
    <iframe src="secret.txt"></iframe>
    <svg><script>window.pwned = 3</script></svg>
    <style>body { display: none }</style>

    [klik](javascript:window.pwned=4) <a href="javascript:window.pwned=5">x</a> ![s](secret.txt)

    $\\href{javascript:window.pwned=6}{x}$

    ```mermaid
    flowchart LR
      A["<img src=x onerror='window.pwned=7'>"] --> B
      click A "javascript:window.pwned=8"
    ```
    """.write(to: bad, atomically: true, encoding: .utf8)
    let (_, h) = try await open(bad)
    await pause(0.5)
    check("hostile document runs nothing", (await h.js("document.querySelectorAll('a').forEach(a => a.click()); return window.pwned ?? null")) is NSNull?)
    let left = await h.js("return document.querySelectorAll('iframe, #marka-content style:not(svg style), #marka-content script, [onerror]').length + ':' + document.querySelectorAll('[href^=\"javascript\"]').length") as? String
    check("hostile markup removed", left == "0:0", left ?? "")
    let fetched = await h.js("try { const r = await fetch('marka://doc\(secret.path)'); return await r.text() } catch (e) { return 'blocked' }") as? String
    check("local non-image files stay unreadable", fetched == "blocked", fetched ?? "")

    print("\(checks - failures)/\(checks) checks passed; output in \(output.path)")
    for d in NSDocumentController.shared.documents { d.updateChangeCount(.changeCleared); d.close() }
    try? FileManager.default.removeItem(at: folder)
    try? FileManager.default.removeItem(at: elsewhere)
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.mainMenu = MainMenu.build()
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { print("FAIL timed out"); exit(2) }
Task { @MainActor in
    do { try await run() } catch { print("FAIL \(error)"); failures += 1 }
    exit(failures == 0 ? 0 : 1)
}
app.run()
