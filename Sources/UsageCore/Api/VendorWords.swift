import Foundation

/// What a vendor wrote about an offer, to be shown word for word and as the
/// vendor's (spec §10 amendment 2026-12-25). It comes from a server through a
/// file, so it is made plain before anything keeps it.
///
/// NOTHING READS IT, but for one yes or no: whether it speaks of a reset
/// (`speaksOfReset`). A date, an amount, a kind or a count named in here is for
/// the person: no code may take one out of it.
public struct VendorWords: Codable, Sendable, Equatable {
    /// The first line.
    public let headline: String
    /// What follows it, on one line. The first line again, at length, where
    /// it was too long for a headline; nil when there is nothing more.
    public let text: String?
    /// Whose words, and where they were found, in the provider's phrase.
    /// Every face that has room says so.
    public let source: String

    /// `headline` and `text` together.
    public static let longest = 400
    static let longestHeadline = 80
    /// Fewer words are a name or a code, not a sentence.
    static let fewestWords = 3
    /// Accents on one letter. No writing needs more, and a pile of them is
    /// drawn over the lines above.
    static let mostAccents = 3

    public init(headline: String, text: String?, source: String) {
        self.headline = headline
        self.text = text
        self.source = source
    }

    /// Nil for anything that isn't a sentence.
    public init?(untrusted raw: String, source: String) {
        // Ten times what is kept; the rest isn't worth the look.
        let lines = String(raw.unicodeScalars.prefix(Self.longest * 10))
            .split(whereSeparator: \.isNewline)
            .map { Self.plain(String($0)) }.filter { !$0.isEmpty }
        guard let first = lines.first,
              lines.joined(separator: " ").split(separator: " ")
                  .count(where: { $0.contains(where: \.isLetter) }) >= Self.fewestWords
        else { return nil }
        let headline = Self.cut(first, to: Self.longestHeadline)
        let more = (headline == first ? Array(lines.dropFirst()) : lines).joined(separator: " ")
        self.init(
            headline: headline,
            text: more.isEmpty
                ? nil : Self.cut(more, to: Self.longest - headline.unicodeScalars.count),
            source: source)
    }

    /// One line without its Markdown and without anything that can't be seen
    /// or that turns the reading direction. Cleaned after the Markdown is
    /// read, because an entity ("&#x202E;") can spell such a character.
    static func plain(_ line: String) -> String {
        let unmarked = line.replacing(/^\s*(?:(?:#{1,6}|>|[-*])\s+)+/, with: "")
        let read = (try? AttributedString(
            markdown: unmarked,
            options: .init(
                interpretedSyntax: .inlineOnlyPreservingWhitespace,
                failurePolicy: .returnPartiallyParsedIfPossible)))
            .map { String($0.characters) } ?? unmarked
        let visible = String(String.UnicodeScalarView(read.unicodeScalars.compactMap {
            $0.properties.isWhitespace ? " " : isInvisible($0) ? nil : $0
        }))
        // Stars whose pair is on another line, or was hidden until now.
        let unstarred = visible.replacing("**", with: "").replacing("`", with: "")
        // Last, when nothing can go from between two accents any more.
        var accents = 0
        let settled = unstarred.unicodeScalars.filter {
            accents = isAccent($0) ? accents + 1 : 0
            return accents <= mostAccents
        }
        return String(settled).split(separator: " ").joined(separator: " ")
    }

    private static func isAccent(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark: true
        default: false
        }
    }

    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .privateUse, .surrogate, .unassigned: true
        // The blank Braille cell is the one blank Unicode calls a symbol.
        default: scalar.properties.isDefaultIgnorableCodePoint || scalar == "\u{2800}"
        }
    }

    /// Cut at a word, with "…". Counted in scalars, the larger count.
    static func cut(_ text: String, to limit: Int) -> String {
        guard text.unicodeScalars.count > limit else { return text }
        var kept = "", count = 0
        for character in text {
            count += character.unicodeScalars.count
            guard count < limit else { break }
            kept.append(character)
        }
        if text.dropFirst(kept.count).first != " ", let space = kept.lastIndex(of: " ") {
            kept = String(kept[..<space])
        }
        return kept.trimmingCharacters(in: .whitespaces) + "…"
    }
}
