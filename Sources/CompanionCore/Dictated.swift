import Foundation

/// A word or phrase the speech engine gets wrong, and what to write instead.
public struct WordFix: Equatable, Codable, Identifiable, Sendable {
    public var heard: String
    public var write: String
    public var id: String { heard.lowercased() }

    /// nil if there is nothing in it to look for.
    public init?(heard: String, write: String) {
        let heard = heard.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let write = write.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty, !write.isEmpty else { return nil }
        self.heard = heard
        self.write = write
    }
}

/// What was said, made ready to paste.
public enum Dictated {
    /// `follows`: nothing was typed or clicked since the dictation before it was pasted.
    public static func text(_ said: String, fixes: [WordFix], follows: Bool = false) -> String {
        var text = said.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // The longest first, so "key map file" isn't spoiled by "key map".
        for fix in fixes.sorted(by: { $0.heard.count > $1.heard.count }) { text = apply(fix, to: text) }
        guard !text.isEmpty else { return "" }
        // A few words are more often a name or something to search for than a sentence.
        if text.hasSuffix("."), !text.dropLast().contains(where: { ".!?".contains($0) }), text.split(separator: " ").count <= 3 { text.removeLast() }
        return follows ? " " + text : text
    }

    /// Whole words only (don't is one), in capitals or not, and with any space or hyphen between them.
    private static func apply(_ fix: WordFix, to text: String) -> String {
        let words = fix.heard.split(whereSeparator: { $0 == " " || $0 == "-" }).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty,
              let pattern = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + words.joined(separator: "[ -]") + "(?![\\p{L}\\p{N}]|['’]t\\b)", options: .caseInsensitive) else { return text }
        return pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: NSRegularExpression.escapedTemplate(for: fix.write))
    }
}
