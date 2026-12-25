import MarkaCore
import UniformTypeIdentifiers
import WebKit

/// Serves `marka://app/…` (the bundled preview page) and `marka://doc/<absolute path>` (local images).
/// Only image files are served from disk, so a document cannot pull in anything else.
final class LocalFileSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "marka"
    static var webRoot = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true)

    static func fileURL(for url: URL) -> URL? {
        let path = url.path(percentEncoded: false)
        switch url.host() {
        case "app":
            let file = webRoot.appendingPathComponent(path).standardizedFileURL
            return file.path.hasPrefix(webRoot.standardizedFileURL.path + "/") ? file : nil
        case "doc":
            return URL(fileURLWithPath: path)
        default:
            return nil
        }
    }

    private var active = Set<ObjectIdentifier>()

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = Self.fileURL(for: url),
              url.host() == "app" || ImageImporter.isImage(file) else {
            task.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        let id = ObjectIdentifier(task)
        active.insert(id)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Data(contentsOf: file, options: .mappedIfSafe) }
            DispatchQueue.main.async {
                guard self?.active.remove(id) != nil else { return }  // stopped meanwhile
                switch result {
                case .success(let data):
                    let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                    task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                        "Content-Type": type, "Content-Length": String(data.count), "Cache-Control": "no-cache",
                    ])!)
                    task.didReceive(data)
                    task.didFinish()
                case .failure(let error):
                    task.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }
}
