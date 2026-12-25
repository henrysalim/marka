import Foundation

/// Puts images next to a Markdown document and builds the Markdown that points at them.
public struct ImageImporter {
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "heif", "avif", "tif", "tiff", "bmp", "ico",
    ]
    public static let folderName = "assets"

    public static func isImage(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    private let directory: URL
    private var assets: URL { directory.appendingPathComponent(Self.folderName, isDirectory: true) }

    /// - Parameter directory: the folder that holds the Markdown document.
    public init(directory: URL) {
        self.directory = directory.standardizedFileURL
    }

    /// Copies `source` into `assets/` and returns its path relative to the document.
    /// An image already somewhere under the document's folder is referenced in place.
    public func importFile(_ source: URL) throws -> String {
        if let path = relativePath(of: source) { return path }
        return try store(name: source.lastPathComponent, matches: {
            FileManager.default.contentsEqual(atPath: source.path, andPath: $0.path)
        }, write: {
            try FileManager.default.copyItem(at: source, to: $0)
        })
    }

    /// Writes image bytes (a pasted screenshot, say) into `assets/` and returns the relative path.
    public func importData(_ data: Data, name: String) throws -> String {
        try store(name: name, matches: {
            (try? Data(contentsOf: $0)) == data
        }, write: {
            try data.write(to: $0, options: .withoutOverwriting)
        })
    }

    private func relativePath(of source: URL) -> String? {
        let root = directory.resolvingSymlinksInPath().pathComponents
        let file = source.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard file.count > root.count, Array(file.prefix(root.count)) == root else { return nil }
        return file.dropFirst(root.count).joined(separator: "/")
    }

    /// Picks `name`, `name-1`, `name-2`, … : an identical file is reused, a different one is never overwritten.
    private func store(name: String, matches: (URL) -> Bool, write: (URL) throws -> Void) throws -> String {
        let manager = FileManager.default
        try manager.createDirectory(at: assets, withIntermediateDirectories: true)
        let clean = name.precomposedStringWithCanonicalMapping as NSString
        let stem = clean.deletingPathExtension, ext = clean.pathExtension
        var attempt = 0
        while true {
            let candidate = (attempt == 0 ? stem : "\(stem)-\(attempt)") + (ext.isEmpty ? "" : ".\(ext)")
            let target = assets.appendingPathComponent(candidate, isDirectory: false)
            if !manager.fileExists(atPath: target.path) {
                try write(target)
                return "\(Self.folderName)/\(candidate)"
            }
            if matches(target) { return "\(Self.folderName)/\(candidate)" }
            attempt += 1
        }
    }

    /// `![alt](path)` with everything that would break the syntax escaped.
    public static func markdown(forPath path: String) -> String {
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        var alt = ""
        for c in stem {
            if "[]\\`*_<>$".contains(c) { alt.append("\\") }
            alt.append(c)
        }
        return "![\(alt)](\(encode(path)))"
    }

    /// Percent-encodes only what Markdown or URLs would misread, so other scripts stay readable.
    static func encode(_ path: String) -> String {
        var out = ""
        for scalar in path.unicodeScalars {
            let special = scalar.value < 0x21 || scalar.value == 0x7F || scalar.properties.isWhitespace
                || "()<>[]%#?\"'\\&*`$:|^{}".unicodeScalars.contains(scalar)
            if special {
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
