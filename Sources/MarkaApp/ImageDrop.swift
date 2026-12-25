import AppKit
import MarkaCore
import UniformTypeIdentifiers

/// What a drag or paste carries that Marka treats specially.
enum DropContent {
    case images([ImageSource])
    case documents([URL])

    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
    static let imageDataTypes: [(NSPasteboard.PasteboardType, String)] = [
        (.png, "png"), (.init("public.jpeg"), "jpg"), (.init("com.compuserve.gif"), "gif"), (.tiff, "tiff"),
    ]
    static var pasteboardTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) } + imageDataTypes.map(\.0)
    }

    /// - Parameter pasting: text wins over image data when pasting, because apps such as Excel
    ///   put a picture of the copied cells next to the text.
    init?(_ pasteboard: NSPasteboard, pasting: Bool = false) {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty {
            let images = files.filter(ImageImporter.isImage)
            if !images.isEmpty { self = .images(images.map(ImageSource.file)); return }
            let documents = files.filter { Self.markdownExtensions.contains($0.pathExtension.lowercased()) }
            guard !documents.isEmpty, !pasting else { return nil }
            self = .documents(documents)
            return
        }
        let promises = (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? [])
            .filter { $0.fileTypes.contains { UTType($0)?.conforms(to: .image) ?? false } }
        if !promises.isEmpty { self = .images(promises.map(ImageSource.promise)); return }

        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
           text.range(of: #"^https?://\S+$"#, options: .regularExpression) == nil { return nil }
        for (type, ext) in Self.imageDataTypes {
            guard let data = pasteboard.data(forType: type) else { continue }
            if ext == "tiff" {
                guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { continue }
                self = .images([.data(png, ext: "png")])
            } else {
                self = .images([.data(data, ext: ext)])
            }
            return
        }
        return nil
    }
}

enum ImageSource {
    case file(URL)
    case data(Data, ext: String)
    case promise(NSFilePromiseReceiver)

    private static let queue = OperationQueue()

    /// Turns promises into real files. `ready` runs on the main thread, once per batch that arrives.
    static func resolve(_ sources: [ImageSource], ready: @escaping ([ImageSource]) -> Void) {
        var immediate: [ImageSource] = []
        for source in sources {
            guard case .promise(let receiver) = source else { immediate.append(source); continue }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Marka-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                DispatchQueue.main.async {
                    if let error { NSApp.presentError(error) } else { ready([.file(url)]) }
                }
            }
        }
        if !immediate.isEmpty { DispatchQueue.main.async { ready(immediate) } }
    }

    /// Copies the image next to the document and returns the Markdown for it.
    func markdown(using importer: ImageImporter) throws -> String {
        switch self {
        case .file(let url):
            return ImageImporter.markdown(forPath: try importer.importFile(url))
        case .data(let data, let ext):
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyyMMdd-HHmmss"
            return ImageImporter.markdown(forPath: try importer.importData(data, name: "image-\(format.string(from: Date())).\(ext)"))
        case .promise:
            preconditionFailure("Promises are resolved before importing")
        }
    }
}
