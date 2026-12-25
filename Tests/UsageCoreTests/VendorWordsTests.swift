import Foundation
import Testing

@testable import UsageCore

/// A vendor's own sentence about an offer: made plain, kept word for word,
/// read by nobody (but for one word: `ResetAnnouncementTests`). Every text but the capture's is invented.
@Suite("Vendor's words")
struct VendorWordsTests {
    static let source = "Anthropic's words, from Claude Code"

    private func words(_ raw: String) -> VendorWords? { VendorWords(untrusted: raw, source: "s") }

    // MARK: - The text

    @Test("the first line is the headline, the rest one line, the marks gone")
    func plain() {
        #expect(words("**Two things**\nThe first is `a.example/x`.\r\nYou've got the *second* & more.")
            == VendorWords(
                headline: "Two things",
                text: "The first is a.example/x. You've got the second & more.", source: "s"))
        #expect(words("# A big headline\n\n> Quoted words\n- and a list")
            == VendorWords(headline: "A big headline", text: "Quoted words and a list", source: "s"))
        #expect(words("Only one line here") == VendorWords(headline: "Only one line here", text: nil, source: "s"))
        // A link keeps its words and loses its address; marks across lines go too.
        #expect(words("See [the terms](https://a.example/t) first")?.headline == "See the terms first")
        #expect(words("**Bold over\ntwo whole lines**")?.text == "two whole lines")
        // What only looks like a mark stays.
        #expect(words("Keep snake_case and 5 * 3")?.headline == "Keep snake_case and 5 * 3")
    }

    @Test("what can't be seen, or turns the reading direction, goes", arguments: [
        "\u{202E}", "\u{200F}", "\u{2067}", "\u{200B}", "\u{FEFF}", "\u{00AD}", "\u{0007}", "\u{001B}",
        "\u{3164}", "\u{2800}", "\u{E0041}", "\u{E000}", "&#x202E;",
    ])
    func invisible(mark: String) {
        #expect(words("Free\(mark)dom for all\nand\(mark) more")
            == VendorWords(headline: "Freedom for all", text: "and more", source: "s"))
    }

    @Test("spaces of every kind are one space")
    func spaces() {
        #expect(words("  one\t two\u{00A0}\u{2003}three  ")?.headline == "one two three")
        // A line break of every kind ends the headline.
        for mark in ["\n", "\r\n", "\u{2028}", "\u{2029}", "\u{85}"] {
            #expect(words("one two\(mark)three")?.headline == "one two")
        }
    }

    @Test("a name, a code or nothing is no sentence", arguments: [
        "", " \n ", "snow", "two words", "\u{200B}\n**", "- - - -", "1 2 3 4", "v2 · banner · 7",
    ])
    func noSentence(raw: String) {
        #expect(words(raw) == nil)
    }

    @Test("too long is cut at a word, 400 characters in all")
    func long() throws {
        let exact = String(repeating: "word ", count: 78) + "end"
        #expect(try #require(words("One two\n" + exact)).text == exact)
        let cut = try #require(words("One two\n" + String(repeating: "word ", count: 5000)))
        let text = try #require(cut.text)
        #expect(text.hasSuffix("word…") && (cut.headline + text).count <= VendorWords.longest)
        // A first line too long for a headline is told in full below it.
        let line = String(repeating: "word ", count: 30) + "end"
        let one = try #require(words(line))
        #expect(one.headline.hasSuffix("word…") && one.headline.count <= VendorWords.longestHeadline)
        #expect(one.text == line)
        // No space to cut at.
        #expect(VendorWords.cut(String(repeating: "x", count: 50), to: 10) == String(repeating: "x", count: 9) + "…")
    }

    @Test("a pile of accents is cut down, real ones stay")
    func accents() {
        let pile = String(repeating: "\u{0301}", count: 900)
        #expect(words("A free re\(pile)set")?.headline == "A free re\u{0301}\u{0301}\u{0301}set")
        // Nothing that goes from between them starts the count again.
        for gone in ["\u{200B}", "`", "\\*\\*"] {
            let hidden = String(repeating: "\u{0301}\u{0301}" + gone, count: 100)
            let read = words("A free re\(hidden)set")?.headline.unicodeScalars.filter { $0 == "\u{0301}" }
            #expect((read?.count ?? 0) <= VendorWords.mostAccents, "\(gone)")
        }
        // Vietnamese, taken apart, and pointed Hebrew.
        for real in ["Tie\u{0302}\u{0301}ng Vie\u{0323}\u{0302}t for you", "שַׁבָּת שָׁלוֹם לָךְ"] {
            #expect(words(real)?.headline == real)
        }
    }

    /// What is left is only ever text: nothing that a terminal obeys, and
    /// nothing that turns into something else when it is decoded once more.
    @Test("a terminal escape and a doubly written entity are left as plain letters")
    func inert() throws {
        // Colour, a hyperlink, the window's title, and the 8-bit forms.
        let escapes = "\u{1B}[31mRed\u{1B}[0m \u{1B}]8;;https://a.example\u{07}link\u{1B}]8;;\u{07} \u{9B}2Jand \u{9D}0;t\u{9C} more"
        let read = try #require(words(escapes))
        #expect(read.headline == "[31mRed[0m ]8;;https://a.examplelink]8;; 2Jand 0;t more")
        #expect(read.headline.unicodeScalars.allSatisfy { $0.value >= 0x20 && !(0x7F...0x9F).contains($0.value) })
        // Decoded once, by the Markdown; the letters that result are kept.
        #expect(words("Use &amp;#x202E; and &amp;lt;b&amp;gt; here")?.headline == "Use &#x202E; and &lt;b&gt; here")
        #expect(words("&#91;one&#93;(https://a.example) two three")?.headline == "[one](https://a.example) two three")
        // An image is its caption, and nothing is fetched for it.
        #expect(words("![A nice picture](https://a.example/p.png) here")?.headline == "A nice picture here")
    }

    /// Read on the engine's own thread at every landing point, off a small
    /// stack: a crash here would be a crash at every start.
    @Test("text made to choke a Markdown reader comes back", arguments: [
        "*a ", "**a ", "_a ", "[a ", "![a](", "<a ", "`a ", "\\", "&#", "a**b c", "~~a ", "> a ", "[a](b) ", "\u{0301}",
    ])
    func hostile(piece: String) {
        let many = String(repeating: piece, count: 20000)
        for raw in [many, many + String(repeating: "a* ]) ", count: 20000), "One two three\n" + many] {
            let read = words(raw)
            #expect((read.map { ($0.headline + ($0.text ?? "")).unicodeScalars.count } ?? 0) <= VendorWords.longest)
        }
        let nested = String(repeating: piece, count: 300) + String(repeating: String(piece.reversed()), count: 300)
        _ = words(nested)
    }

    // MARK: - Recognising the entry

    private func offers(_ entry: Any, banner: Bool = false) throws -> [Promotion] {
        let data = try PromotionTests.record { flags in
            flags = ["some_new_code_name": entry]
            if banner { flags["tengu_rate_limit_promo_notices"] = [["text": "x"]] }
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "words-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return ClaudeAccountIdentitySource(fileURL: file).currentRecord().promotions?.promotions ?? []
    }

    private func entry(_ changes: [String: Any] = [:]) -> [String: Any] {
        ["from": "2026-12-21T19:00:00Z", "to": "2027-01-04T00:00:00Z", "notice": "**A free reset**\nUse it soon."]
            .merging(changes) { $1 }
    }

    @Test("a sentence and two dates are enough, and nobody is told an end")
    func wordsAlone() throws {
        for changes in [[:], ["label": "Holiday"], ["label": "see a.example"], ["label": 5]] as [[String: Any]] {
            let read = try offers(entry(changes))
            #expect(read.map(\.caption) == ["A free reset"])
            #expect(read.map(\.label) == [nil] && read.map(\.tellsEnd) == [false])
            #expect(read.first?.multiplier == nil && read.first?.words?.source == Self.source)
        }
    }

    @Test("beside an amount the end is the amount's; a label without one tells none")
    func beside() throws {
        let amount = try offers(entry(["label": "2x", "partialLabel": "Up to 2x"]))
        #expect(amount.map(\.caption) == ["Up to 2x usage"] && amount.map(\.tellsEnd) == [true])
        #expect(amount.first?.words?.headline == "A free reset")
        let named = try offers(entry(["label": "Free reset"]), banner: true)
        #expect(named.map(\.caption) == ["Free reset"] && named.map(\.tellsEnd) == [false])
    }

    @Test("without two good dates, or with no sentence, it is nothing", arguments: [
        ["to": NSNull()], ["from": NSNull()], ["to": "soon"], ["to": "2026-12-20T00:00:00Z"],
        ["to": "2099-01-01T00:00:00Z"], ["notice": NSNull()], ["notice": "snow"], ["notice": 7],
        ["notice": ["text": "A free reset for you"]],
        // The letter's shape: an `until` where an offer has a `to`.
        ["to": NSNull(), "until": "2027-01-04T00:00:00Z", "line": "A letter for you"],
    ] as [[String: any Sendable]])
    func nothing(changes: [String: any Sendable]) throws {
        #expect(try offers(entry(changes)).isEmpty)
    }

    /// Nothing in the shape says "offer", and no code reads the text to find
    /// out. So it is shown as what it is, Anthropic's own words, and without
    /// anything of ours that could be wrong about it.
    @Test("a dated notice that is no offer is told as well, with no claim of ours")
    func notAnOffer() throws {
        let read = try offers(["from": "2026-12-21T19:00:00Z", "to": "2027-01-04T00:00:00Z",
                               "notice": "A command has a new name", "enabled": true])
        #expect(read.count == 1 && read[0].label == nil && read[0].multiplier == nil && !read[0].tellsEnd)
        var ledger = NoticeLedger()
        NoticeDetector.apply(promotions: read, now: now, into: &ledger)
        let card = try #require(cards(ledger, at: now).first)
        #expect(card.title == "A command has a new name · Claude" && card.detail == Self.source)
        #expect(card.quiet == true && !card.lightsMenuBarDot)
        let status = PromotionStatus(read[0], timeZone: .gmt, locale: Locale(identifier: "en_US_POSIX"))
        #expect(status.caption == "A command has a new name" && status.endsCaption.isEmpty)
    }

    // MARK: - The notice

    private let now = PromotionTests.now
    private let hour: TimeInterval = 3600
    private let words = VendorWords(headline: "2x and a free gift", text: "Use it by Friday.", source: source)
    private var plainOffer: Promotion { PromotionTests.offer }
    private var offer: Promotion {
        Promotion(label: "Up to 2x", startsAt: plainOffer.startsAt, endsAt: plainOffer.endsAt, words: words)
    }
    private var announcement: Promotion {
        Promotion(label: nil, startsAt: plainOffer.startsAt, endsAt: plainOffer.endsAt, words: words)
    }

    private func cards(_ ledger: NoticeLedger, at now: Date, label: String? = nil) -> [NoticeCard] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return NoticePhrasing.card(
            pending: ledger.pending, serviceName: "Claude", accountLabels: label.map { ["default": $0] } ?? [:],
            now: now, calendar: calendar, locale: Locale(identifier: "en_US_POSIX")).items
    }

    @Test("the headline is the title, the sentence is marked, and no date of ours stands beside it")
    func notice() throws {
        var ledger = NoticeLedger()
        NoticeDetector.apply(promotions: [offer], now: now, into: &ledger)
        let card = try #require(cards(ledger, at: now).first)
        #expect(card.title == "2x and a free gift · Claude" && card.words == words)
        #expect(card.detail == Self.source && card.quiet == true)
        #expect(cards(ledger, at: now, label: "a@example.com").first?.detail == "a@example.com · \(Self.source)")
        #expect(ClaudeProvider().noticeDestination(for: card) == .web(ClaudeProvider().links.usageSettings!))

        // The one about the end names the amount alone, and carries no sentence.
        let late = offer.endsAt.addingTimeInterval(-hour)
        NoticeDetector.apply(promotions: [offer], now: late, into: &ledger)
        let ending = try #require(cards(ledger, at: late).first { $0.kind == "promotionEnding" })
        #expect(ending.title == "Up to 2x usage ends soon · Claude" && ending.words == nil)
    }

    @Test("first seen in its last hours, the sentence is told beside the end")
    func late() {
        var ledger = NoticeLedger()
        NoticeDetector.apply(promotions: [offer], now: offer.endsAt.addingTimeInterval(-hour), into: &ledger)
        #expect(Set(ledger.notices.map(\.kind)) == ["promotion", "promotionEnding"])
    }

    @Test("an offer known by its sentence alone never says that it ends")
    func announced() {
        var ledger = NoticeLedger()
        // One with a label began the same minute: neither hides the other.
        NoticeDetector.apply(promotions: [announcement, plainOffer], now: now, into: &ledger)
        #expect(ledger.pending.count == 2)
        NoticeDetector.apply(promotions: [announcement], now: announcement.endsAt.addingTimeInterval(-60), into: &ledger)
        #expect(ledger.pending.map(\.subject) == [words.headline])
        #expect(!ledger.notices.contains { $0.kindValue == .promotionEnding })
        #expect(cards(ledger, at: announcement.endsAt).isEmpty)
    }

    @Test("dismissed before its sentence was known, it is told again once", arguments: [true, false])
    func toldAgain(dismissed: Bool) {
        var ledger = NoticeLedger()
        let id = Notice.promotionID(profileID: "default", startsAt: offer.startsAt)
        NoticeDetector.apply(promotions: [plainOffer], now: now, into: &ledger)
        ledger.markSeen(ids: [id], at: now)
        if dismissed { ledger.dismiss(id: id, at: now) }
        NoticeDetector.apply(promotions: [offer], now: now, into: &ledger)
        #expect(ledger.pending.map(\.words) == [words] && ledger.pending.first?.seenAt == nil)
        // Waved away again it stays away: the sentence edited, gone, or back.
        ledger.dismiss(id: id, at: now)
        let edited = VendorWords(headline: "Other words", text: nil, source: Self.source)
        for next in [edited, nil, words] {
            NoticeDetector.apply(
                promotions: [Promotion(label: "2x", startsAt: offer.startsAt, endsAt: offer.endsAt, words: next)],
                now: now, into: &ledger)
            #expect(ledger.pending.isEmpty && ledger.notices.count == 1)
        }
    }

    /// A version that doesn't know `words` reads past it, and writes the row
    /// back without it. This one's own file keeps it, or every restart would
    /// tell a dismissed offer again.
    @Test("notices.json: kept over a restart, and readable by the version before")
    func file() throws {
        struct Before: Decodable {
            struct Row: Decodable { let id: String, kind: String, subject: String?, dismissedAt: Date? }
            let version: Int, notices: [Row]
        }
        let dir = FileManager.default.temporaryDirectory.appending(path: "words-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var ledger = NoticeLedger(directory: dir)
        NoticeDetector.apply(promotions: [offer, announcement], now: now, into: &ledger)
        ledger.dismissAll(at: now)
        ledger = NoticeLedger(directory: dir)
        #expect(ledger.notices.map(\.words) == [words, words])
        let changed = NoticeDetector.apply(promotions: [offer, announcement], now: now, into: &ledger)
        #expect(!changed && ledger.pending.isEmpty)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let before = try decoder.decode(Before.self, from: Data(contentsOf: dir.appending(path: "notices.json")))
        #expect(before.version == 1 && before.notices.allSatisfy { $0.kind == "promotion" && $0.dismissedAt != nil })
        #expect(Set(before.notices.map(\.subject)) == ["Up to 2x", words.headline])
    }

    // MARK: - The digest

    @Test("the digest and back: an old reader's keys are all there")
    func digest() throws {
        for promotion in [offer, announcement, plainOffer] {
            let status = PromotionStatus(
                promotion, timeZone: TimeZone(identifier: "Asia/Kolkata")!, locale: Locale(identifier: "en_US_POSIX"))
            let data = try LiveState.encoder().encode(status)
            #expect(try LiveState.decoder().decode(PromotionStatus.self, from: data).promotion.looksLike(promotion))
            let keys = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
            #expect(Set(keys).isSuperset(of: ["label", "startsAt", "endsAt", "caption", "endsCaption"]))
            #expect(keys.contains("words") == (promotion.words != nil))
        }
    }
}
