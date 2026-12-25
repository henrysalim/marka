import Foundation
import MarkaCore

// A plain executable rather than a test target: Swift Testing and XCTest need the full Xcode.
var failures = 0, checks = 0
func expect(_ ok: @autoclosure () throws -> Bool, line: Int = #line) {
    checks += 1
    do { if try ok() { return }; print("FAIL line \(line)") } catch { print("FAIL line \(line): \(error)") }
    failures += 1
}
private func tempDir() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}
private func apply(_ e: TextEdit, _ s: String) -> String {
    (s as NSString).replacingCharacters(in: e.range, with: e.replacement)
}

struct ImageImporterTests {
    func copiesReusesAndNeverOverwrites() throws {
        let doc = tempDir(), a = tempDir(), b = tempDir()
        try Data("one".utf8).write(to: a.appendingPathComponent("pic.png"))
        try Data("two".utf8).write(to: b.appendingPathComponent("pic.png"))
        let importer = ImageImporter(directory: doc)
        expect(try importer.importFile(a.appendingPathComponent("pic.png")) == "assets/pic.png")
        expect(try importer.importFile(b.appendingPathComponent("pic.png")) == "assets/pic-1.png")
        expect(try importer.importFile(a.appendingPathComponent("pic.png")) == "assets/pic.png")
        expect(try importer.importFile(b.appendingPathComponent("pic.png")) == "assets/pic-1.png")
        expect(try Data(contentsOf: doc.appendingPathComponent("assets/pic.png")) == Data("one".utf8))
        expect(try Data(contentsOf: doc.appendingPathComponent("assets/pic-1.png")) == Data("two".utf8))
    }
    func referencesImagesAlreadyInTheFolder() throws {
        let doc = tempDir()
        try FileManager.default.createDirectory(at: doc.appendingPathComponent("img"), withIntermediateDirectories: true)
        let f = doc.appendingPathComponent("img/x.png")
        try Data("x".utf8).write(to: f)
        expect(try ImageImporter(directory: doc).importFile(f) == "img/x.png")
        expect(!FileManager.default.fileExists(atPath: doc.appendingPathComponent("assets").path))
    }
    func siblingFolderWithSamePrefixIsNotInside() throws {
        let root = tempDir(), doc = root.appendingPathComponent("notes"), other = root.appendingPathComponent("notes-old")
        for d in [doc, other] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("x".utf8).write(to: other.appendingPathComponent("x.png"))
        expect(try ImageImporter(directory: doc).importFile(other.appendingPathComponent("x.png")) == "assets/x.png")
    }
    func pastedData() throws {
        let doc = tempDir(), importer = ImageImporter(directory: doc)
        expect(try importer.importData(Data([1]), name: "image.png") == "assets/image.png")
        expect(try importer.importData(Data([2]), name: "image.png") == "assets/image-1.png")
        expect(try importer.importData(Data([1]), name: "image.png") == "assets/image.png")
    }
    func escapesMarkdown() {
        expect(ImageImporter.markdown(forPath: "assets/Screen Shot (1).png") == "![Screen Shot (1)](assets/Screen%20Shot%20%281%29.png)")
        expect(ImageImporter.markdown(forPath: "assets/a[b]_c.png") == #"![a\[b\]\_c](assets/a%5Bb%5D_c.png)"#)
        expect(ImageImporter.markdown(forPath: "assets/foto é 日本.png") == "![foto é 日本](assets/foto%20é%20日本.png)")
        expect(ImageImporter.markdown(forPath: "assets/5.30\u{202F}PM.png").hasSuffix("(assets/5.30%E2%80%AFPM.png)"))
    }
}

struct EditingTests {
    private func toggled(_ m: String, _ s: String, _ loc: Int, _ len: Int) -> String {
        apply(MarkdownEditing.toggle(m, in: s as NSString, selection: NSRange(location: loc, length: len)), s)
    }
    func toggles() {
        expect(toggled("**", "a word b", 2, 4) == "a **word** b")
        expect(toggled("**", "a **word** b", 4, 4) == "a word b")
        expect(toggled("**", "a **word** b", 2, 8) == "a word b")
        expect(toggled("*", "a **word** b", 4, 4) == "a ***word*** b")
        expect(toggled("*", "a ***word*** b", 5, 4) == "a **word** b")
        expect(toggled("*", "*x*", 1, 1) == "x")
        expect(toggled("**", "", 0, 0) == "****")
    }
    func links() {
        let e = MarkdownEditing.link(in: "go here", selection: NSRange(location: 3, length: 4))
        expect(apply(e, "go here") == "go [here](url)")
        expect((apply(e, "go here") as NSString).substring(with: e.selection) == "url")
        let u = "https://a.co"
        expect(apply(MarkdownEditing.link(in: u as NSString, selection: NSRange(location: 0, length: 12)), u) == "[](https://a.co)")
    }
    private func enter(_ s: String) -> String? {
        MarkdownEditing.newline(in: s as NSString, selection: NSRange(location: (s as NSString).length, length: 0)).map { apply($0, s) }
    }
    func newlines() {
        expect(enter("- a") == "- a\n- ")
        expect(enter("  9. a") == "  9. a\n  10. ")
        expect(enter("- [x] a") == "- [x] a\n- [ ] ")
        expect(enter("> a") == "> a\n> ")
        expect(enter("- a\n- ") == "- a\n")
        expect(enter("plain") == nil)
        expect(enter("**bold**") == nil)
        expect(MarkdownEditing.newline(in: "- a", selection: NSRange(location: 0, length: 0)) == nil)
    }
    func insertsBlocks() {
        func ins(_ s: String, _ l: Int) -> String { apply(MarkdownEditing.insertBlock("IMG", afterLine: l, in: s as NSString), s) }
        expect(ins("", 0) == "IMG\n")
        expect(ins("a\n\nb\n", 1) == "a\n\nIMG\n\nb\n")
        expect(ins("a\n\nb\n", 0) == "IMG\n\na\n\nb\n")
        expect(ins("a\n\nb", 9) == "a\n\nb\n\nIMG\n")
        expect(ins("a\n    code", 1) == "a\n\nIMG\n\n    code")
    }
}

struct TextFileTests {
    func roundTrips() throws {
        let samples: [Data] = [
            Data("a\nb".utf8), Data("a\r\nb\r\n".utf8), Data("a\r\nb\nc".utf8), Data("a\rb".utf8), Data(),
            Data([0xEF, 0xBB, 0xBF]) + Data("hé\n".utf8), Data([0x63, 0x61, 0x66, 0xE9, 0x20, 0x61, 0x75]),
        ]
        for s in samples { expect(try TextFile(data: s).data() == s) }
        expect(try TextFile(data: samples[1]).text == "a\nb\n")
    }
}

let images = ImageImporterTests(), editing = EditingTests(), files = TextFileTests()
try images.copiesReusesAndNeverOverwrites()
try images.referencesImagesAlreadyInTheFolder()
try images.siblingFolderWithSamePrefixIsNotInside()
try images.pastedData()
images.escapesMarkdown()
editing.toggles()
editing.links()
editing.newlines()
editing.insertsBlocks()
try files.roundTrips()
print("\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
