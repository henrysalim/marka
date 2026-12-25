import Foundation

/// Text plus the on-disk details needed to write it back the way it was found.
public struct TextFile: Equatable {
    public var text: String
    public var encoding: String.Encoding
    public var hasBOM: Bool
    public var usesCRLF: Bool

    public init(text: String = "", encoding: String.Encoding = .utf8, hasBOM: Bool = false, usesCRLF: Bool = false) {
        self.text = text
        self.encoding = encoding
        self.hasBOM = hasBOM
        self.usesCRLF = usesCRLF
    }

    private static let bom = Data([0xEF, 0xBB, 0xBF])

    public init(data: Data) throws {
        let hasBOM = data.starts(with: Self.bom)
        var decoded = String(data: hasBOM ? data.dropFirst(3) : data, encoding: .utf8)
        var encoding = String.Encoding.utf8
        if decoded == nil {
            var converted: NSString?
            let raw = NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false],
                                              convertedString: &converted, usedLossyConversion: nil)
            guard raw != 0, let converted else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            decoded = converted as String
            encoding = String.Encoding(rawValue: raw)
        }
        var text = decoded!
        // Only a file that is CRLF throughout is normalized, so mixed files survive unchanged.
        let utf16 = text as NSString
        var crlf = 0, lone = 0, previous: unichar = 0
        for i in 0..<utf16.length {
            let c = utf16.character(at: i)
            if c == 10 { if previous == 13 { crlf += 1 } else { lone += 1 } }
            else if previous == 13 { lone += 1 }
            previous = c
        }
        if previous == 13 { lone += 1 }
        let usesCRLF = crlf > 0 && lone == 0
        if usesCRLF { text = text.replacingOccurrences(of: "\r\n", with: "\n") }
        self.init(text: text, encoding: encoding, hasBOM: hasBOM, usesCRLF: usesCRLF)
    }

    public func data() throws -> Data {
        let out = usesCRLF ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
        // Fall back to UTF-8 when an edit added characters the old encoding cannot hold.
        let body = out.data(using: encoding) ?? Data(out.utf8)
        return hasBOM ? Self.bom + body : body
    }
}
