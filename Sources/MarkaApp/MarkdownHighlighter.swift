import AppKit

/// Finds the spans to color in a range of Markdown. Code fences are the only state that crosses lines.
struct MarkdownHighlighter {
    private static let fence = try! NSRegularExpression(pattern: #"^ {0,3}(`{3,}|~{3,})(.*)$"#, options: .anchorsMatchLines)
    private static func rule(_ pattern: String, _ color: NSColor) -> (NSRegularExpression, NSColor) {
        (try! NSRegularExpression(pattern: pattern, options: .anchorsMatchLines), color)
    }
    /// Later rules win where they overlap.
    private static let rules = [
        rule(#"^[ \t]*(?:[-*+]|\d{1,9}[.)])(?=[ \t])(?:[ \t]+\[[ xX]\](?=[ \t]))?"#, .systemOrange),
        rule(#"^[ \t]*>.*$"#, .secondaryLabelColor),
        rule(#"(\*\*|__)(?=\S)[^\n]+?(?<=\S)\1"#, .systemIndigo),
        rule(#"(?<![*\w])\*(?=[^\s*])[^*\n]+?(?<=[^\s*])\*(?![*\w])|(?<![_\w])_(?=[^\s_])[^_\n]+?(?<=[^\s_])_(?![_\w])"#, .systemIndigo),
        rule(#"!?\[[^\]\n]*\]\([^)\n]*\)|https?://[^\s)>]+"#, .linkColor),
        rule(#"^ {0,3}#{1,6}(?=\s).*$"#, .systemBlue),
        rule(#"(?<!`)(`+)(?!`)[^\n]+?(?<!`)\1(?!`)"#, .systemPink),
    ]

    private var fences: [NSRange]?

    mutating func invalidate() { fences = nil }

    private mutating func fenceRanges(_ text: NSString) -> [NSRange] {
        if let fences { return fences }
        var result: [NSRange] = [], open: (start: Int, mark: String)?
        for match in Self.fence.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
            let mark = text.substring(with: match.range(at: 1)), info = text.substring(with: match.range(at: 2))
            if let current = open {
                guard mark.hasPrefix(current.mark), info.allSatisfy(\.isWhitespace) else { continue }
                result.append(NSRange(location: current.start, length: NSMaxRange(match.range) - current.start))
                open = nil
            } else if !(mark.hasPrefix("`") && info.contains("`")) {
                open = (match.range.location, mark)
            }
        }
        if let open { result.append(NSRange(location: open.start, length: text.length - open.start)) }
        fences = result
        return result
    }

    mutating func spans(in text: NSString, range: NSRange) -> [(NSRange, NSColor)] {
        let fences = fenceRanges(text).filter { NSIntersectionRange($0, range).length > 0 }
        var spans: [(NSRange, NSColor)] = []
        for (expression, color) in Self.rules {
            expression.enumerateMatches(in: text as String, range: range) { match, _, _ in
                guard let match, !fences.contains(where: { NSLocationInRange(match.range.location, $0) }) else { return }
                spans.append((match.range, color))
            }
        }
        return spans + fences.map { (NSIntersectionRange($0, range), NSColor.systemPink) }
    }
}
