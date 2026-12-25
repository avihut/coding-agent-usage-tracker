import Foundation
import Testing

@testable import UsageCore

/// A sentence that speaks of a reset is told loudly, once, and nothing but
/// that yes is read out of it. Every text but the capture's is invented.
@Suite("Reset announcements")
struct ResetAnnouncementTests {
    private let now = PromotionTests.now
    private let hour: TimeInterval = 3600
    private let gift = VendorWords(
        headline: "2x and a free reset", text: "Use it by Friday.", source: VendorWordsTests.source)
    private let plain = VendorWords(headline: "More usage for you", text: nil, source: VendorWordsTests.source)

    private func offer(_ words: VendorWords?, label: String? = "Up to 2x", startsIn delay: TimeInterval = 0) -> Promotion {
        Promotion(
            label: label, startsAt: PromotionTests.offer.startsAt.addingTimeInterval(delay),
            endsAt: PromotionTests.offer.endsAt, words: words)
    }

    private func apply(_ promotions: [Promotion], to ledger: inout NoticeLedger, profile: String = "default") {
        NoticeDetector.apply(promotions: promotions, now: now, into: &ledger, profileID: profile)
    }

    private func card(_ ledger: NoticeLedger) -> NoticesCard {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        return NoticePhrasing.card(
            pending: ledger.pending, serviceName: "Claude", now: now, calendar: calendar,
            locale: Locale(identifier: "en_US_POSIX"))
    }

    // MARK: - The yes or no

    @Test("the word, however it is written", arguments: [
        "A free reset", "RESET your week", "Two resets for you", "We are resetting limits", "See a.example/reset.html",
        "“Reset”: one for you", "Limit-reset inside",
    ])
    func yes(text: String) {
        #expect(VendorWords(headline: text, text: nil, source: "s").speaksOfReset)
        #expect(VendorWords(headline: "Something for you", text: text, source: "s").speaksOfReset)
    }

    @Test("inside another word, or not at all", arguments: ["Two new presets", "Set it again", "More usage", ""])
    func no(text: String) {
        let words = VendorWords(headline: text, text: text, source: "s")
        #expect(!words.speaksOfReset && words.resetKey == nil)
    }

    @Test("the key is the sentence's: the same in every run, another for another sentence")
    func key() throws {
        #expect(gift.resetKey == "655448dcf5afb082")
        let later = VendorWords(headline: gift.headline, text: "Use it by Monday.", source: gift.source)
        #expect(later.resetKey != nil && later.resetKey != gift.resetKey)
        // Where the words were found is no part of what was said.
        #expect(VendorWords(headline: gift.headline, text: gift.text, source: "x").resetKey == gift.resetKey)
    }

    @Test("the capture announces one; its snow and its letter don't")
    func capture() {
        #expect(PromotionTests.captured.words?.speaksOfReset == true)
    }

    // MARK: - The notice

    @Test("a reset lights the dot under a title of ours; any other offer stays quiet")
    func loud() throws {
        var ledger = NoticeLedger()
        apply([offer(gift)], to: &ledger)
        let told = card(ledger)
        let row = try #require(told.items.first)
        #expect(told.indicator && row.quiet == nil && row.lightsMenuBarDot)
        #expect(row.title == "Claude announced a reset" && row.words == gift)
        #expect(row.note == "This app can't see whether you still have it.")

        var other = NoticeLedger()
        apply([offer(plain)], to: &other)
        #expect(!card(other).indicator && card(other).items.map(\.note) == [nil])
        #expect(card(other).items.map(\.title) == ["More usage for you · Claude"])
    }

    @Test("no line of ours has a date, an amount or a count from the sentence")
    func ownWords() throws {
        let words = VendorWords(
            headline: "3 free resets", text: "Use them by Dec 28, 5 pm.", source: VendorWordsTests.source)
        var ledger = NoticeLedger()
        apply([offer(words, label: nil)], to: &ledger)
        let row = try #require(card(ledger).items.first)
        for line in [row.title, row.detail ?? "", row.note ?? ""] {
            #expect(!line.contains(/[0-9]/) && !line.contains("Dec"))
        }
    }

    @Test("the notice about the end stays quiet beside it")
    func ending() {
        var ledger = NoticeLedger()
        NoticeDetector.apply(promotions: [offer(gift)], now: offer(gift).endsAt.addingTimeInterval(-hour), into: &ledger)
        let cards = ledger.pending.map {
            NoticePhrasing.card($0, serviceName: "Claude", now: now)
        }
        #expect(Set(cards.map(\.kind)) == ["promotion", "promotionEnding"])
        #expect(cards.filter(\.lightsMenuBarDot).map(\.kind) == ["promotion"])
    }

    // MARK: - Told once

    @Test("dismissed it stays away, also after a restart and when the sentence comes and goes")
    func once() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "resets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var ledger = NoticeLedger(directory: folder)
        apply([offer(gift)], to: &ledger)
        ledger.dismissAll(at: now)
        for words in [gift, plain, nil, gift] {
            ledger = NoticeLedger(directory: folder)
            apply([offer(words)], to: &ledger)
            #expect(ledger.pending.isEmpty && ledger.notices.count == 1)
        }
    }

    @Test("a sentence that begins to speak of a reset, or of another one, is told again")
    func anotherSentence() {
        var ledger = NoticeLedger()
        let second = VendorWords(headline: "Another free reset", text: nil, source: gift.source)
        for words in [plain, gift, second] {
            apply([offer(words)], to: &ledger)
            #expect(ledger.pending.map(\.words) == [words])
            ledger.dismissAll(at: now)
        }
        apply([offer(gift)], to: &ledger)
        #expect(ledger.pending.isEmpty)
    }

    @Test("an offer given another start doesn't tell the same reset again", arguments: [true, false])
    func movedStart(dismissed: Bool) {
        var ledger = NoticeLedger()
        apply([offer(gift)], to: &ledger)
        if dismissed { ledger.dismissAll(at: now) }
        apply([offer(gift, startsIn: hour)], to: &ledger)
        #expect(ledger.notices.count == 2 && ledger.pending.count == (dismissed ? 0 : 1))
    }

    @Test("withdrawn before anybody saw it and back again, it is told", arguments: [0, 3600])
    func unseen(delay: TimeInterval) {
        var ledger = NoticeLedger()
        apply([offer(gift)], to: &ledger)
        apply([], to: &ledger)
        #expect(ledger.pending.isEmpty)
        apply([offer(gift, startsIn: delay)], to: &ledger)
        #expect(ledger.pending.count == 1)
    }

    @Test("two accounts that both carry it are told apart")
    func accounts() {
        var ledger = NoticeLedger()
        apply([offer(gift)], to: &ledger)
        ledger.dismissAll(at: now)
        apply([offer(gift)], to: &ledger, profile: "ab12cd34")
        #expect(ledger.pending.map(\.profileID) == ["ab12cd34"])
    }

    // MARK: - The digest

    @Test("the digest lists each announced reset once, without a date of its own")
    func digest() throws {
        func among(_ promotions: [Promotion]) -> [AnnouncedReset]? {
            AnnouncedReset.among(promotions.map {
                PromotionStatus($0, timeZone: .gmt, locale: Locale(identifier: "en_US_POSIX"))
            })
        }
        #expect(among([offer(plain), offer(nil)]) == nil && AnnouncedReset.among(nil) == nil)
        let found = try #require(among([offer(gift), offer(gift, label: nil), offer(plain)]))
        #expect(found.map(\.words) == [gift])
        #expect(found.first?.key == gift.resetKey)
        let json = try JSONSerialization.jsonObject(with: LiveState.encoder().encode(found)) as? [[String: Any]]
        #expect(json?.first.map { Set($0.keys) } == ["key", "words"])
    }
}
