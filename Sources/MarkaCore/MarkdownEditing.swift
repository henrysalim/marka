import Foundation

/// A text replacement plus where the selection goes afterwards. Ranges are UTF-16, as in NSTextView.
public struct TextEdit: Equatable {
    public var range: NSRange
    public var replacement: String
    public var selection: NSRange

    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }
}

public enum MarkdownEditing {
    /// Adds `marker` around the selection, or removes it when it is already there.
    public static func toggle(_ marker: String, in text: NSString, selection: NSRange) -> TextEdit {
        let m = (marker as NSString).length
        let selected = text.substring(with: selection) as NSString
        let end = NSMaxRange(selection)

        if hasMarker(marker, text, before: selection.location, after: end) {
            return TextEdit(range: NSRange(location: selection.location - m, length: selection.length + 2 * m),
                            replacement: selected as String,
                            selection: NSRange(location: selection.location - m, length: selection.length))
        }
        if selected.length > 2 * m, hasMarker(marker, selected, before: m, after: selected.length - m) {
            let inner = selected.substring(with: NSRange(location: m, length: selected.length - 2 * m))
            return TextEdit(range: selection, replacement: inner,
                            selection: NSRange(location: selection.location, length: selected.length - 2 * m))
        }
        return TextEdit(range: selection, replacement: marker + (selected as String) + marker,
                        selection: NSRange(location: selection.location + m, length: selection.length))
    }

    /// True when `marker` ends at `before` and starts at `after`. Runs of `*` are measured so that
    /// italic (`*`) is not confused with bold (`**`), while `***` counts as both.
    private static func hasMarker(_ marker: String, _ text: NSString, before: Int, after: Int) -> Bool {
        let m = (marker as NSString).length
        let c = (marker as NSString).character(at: 0)
        var left = 0, right = 0
        while before - left - 1 >= 0, text.character(at: before - left - 1) == c { left += 1 }
        while after + right < text.length, text.character(at: after + right) == c { right += 1 }
        let run = min(left, right)
        return m == 1 && c == 0x2A ? run % 2 == 1 : run >= m
    }

    /// `[selection](url)` with the part still to be typed selected.
    public static func link(in text: NSString, selection: NSRange) -> TextEdit {
        let selected = text.substring(with: selection)
        if selected.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil {
            return TextEdit(range: selection, replacement: "[](\(selected))",
                            selection: NSRange(location: selection.location + 1, length: 0))
        }
        return TextEdit(range: selection, replacement: "[\(selected)](url)",
                        selection: NSRange(location: selection.location + selection.length + 3, length: 3))
    }

    private static let listItem = try! NSRegularExpression(
        pattern: #"^([ \t]*(?:>[ \t]?)*[ \t]*)(?:([-*+])|(\d{1,9})([.)]))([ \t]+)(\[[ xX]\][ \t]+)?"#)
    private static let quote = try! NSRegularExpression(pattern: #"^[ \t]*(?:>[ \t]?)+"#)

    /// What Return does inside a list or quote: continue it, or end it when the item is empty.
    /// Returns nil when Return should just insert a newline.
    public static func newline(in text: NSString, selection: NSRange) -> TextEdit? {
        guard selection.length == 0 else { return nil }
        var start = 0, contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: selection)
        let line = text.substring(with: NSRange(location: start, length: contentsEnd - start)) as NSString
        let whole = NSRange(location: 0, length: line.length)
        let caret = selection.location - start

        let prefix: String, length: Int
        if let m = listItem.firstMatch(in: line as String, range: whole) {
            func group(_ i: Int) -> String {
                m.range(at: i).location == NSNotFound ? "" : line.substring(with: m.range(at: i))
            }
            let bullet = group(2).isEmpty ? "\((Int(group(3)) ?? 0) + 1)\(group(4))" : group(2)
            prefix = group(1) + bullet + group(5) + (group(6).isEmpty ? "" : "[ ] ")
            length = m.range.length
        } else if let m = quote.firstMatch(in: line as String, range: whole) {
            prefix = line.substring(with: m.range)
            length = m.range.length
        } else {
            return nil
        }
        guard caret >= length else { return nil }
        if line.substring(from: length).trimmingCharacters(in: .whitespaces).isEmpty {
            return TextEdit(range: NSRange(location: start, length: contentsEnd - start), replacement: "",
                            selection: NSRange(location: start, length: 0))
        }
        let inserted = "\n" + prefix
        return TextEdit(range: selection, replacement: inserted,
                        selection: NSRange(location: selection.location + (inserted as NSString).length, length: 0))
    }

    /// Inserts `snippet` as its own paragraph after the first `line` lines of the text.
    public static func insertBlock(_ snippet: String, afterLine line: Int, in text: NSString) -> TextEdit {
        var position = 0
        for _ in 0..<max(0, line) where position < text.length {
            position = NSMaxRange(text.lineRange(for: NSRange(location: position, length: 0)))
        }
        // Step back over blank lines so the spacing below is the same wherever the drop landed.
        while position > 0, let c = Unicode.Scalar(text.character(at: position - 1)),
              CharacterSet.whitespacesAndNewlines.contains(c) { position -= 1 }
        var following = position
        while following < text.length, let c = Unicode.Scalar(text.character(at: following)),
              CharacterSet.newlines.contains(c) { following += 1 }
        let lead = position == 0 ? "" : "\n\n"
        let trail = following >= text.length ? "\n" : "\n\n"
        let replacement = lead + snippet + trail
        return TextEdit(range: NSRange(location: position, length: following - position), replacement: replacement,
                        selection: NSRange(location: position + ((lead + snippet) as NSString).length, length: 0))
    }
}
