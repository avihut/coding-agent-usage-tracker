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

    private func apply(
        _ promotions: [Promotion], to ledger: inout NoticeLedger, profile: String = "default",
        account: String = "a", isRecent: Bool = true
    ) {
        NoticeDetector.apply(
            promotions: promotions, isRecent: isRecent, account: account, now: now, into: &ledger,
            profileID: profile)
    }

    /// The panel was opened: every row on it counts as seen.
    private func see(_ ledger: inout NoticeLedger) {
        ledger.markSeen(ids: ledger.pending.map(\.id), at: now)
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
        #expect(!words.speaksOfReset && words.resetKey(account: "a") == nil)
    }

    @Test("the key: the same in every run, another for another sentence or sign-in")
    func key() throws {
        let key = try #require(gift.resetKey(account: "a"))
        #expect(key == "7dcbd2312a918416")
        let later = VendorWords(headline: gift.headline, text: "Use it by Monday.", source: gift.source)
        let others = [later.resetKey(account: "a"), gift.resetKey(account: "b")]
        #expect(Set(others + [key]).count == 3 && !others.contains(nil))
        // Where the words were found is no part of what was said.
        #expect(VendorWords(headline: gift.headline, text: gift.text, source: "x").resetKey(account: "a") == key)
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

    // MARK: - Told until a person waves it away, and not after

    /// Opening the panel marks everything on it seen, and so does a terminal
    /// nobody sits at. Only the person's click takes the dot away.
    @Test("seen, the dot stays; dismissed, it goes out")
    func dot() {
        var ledger = NoticeLedger()
        apply([offer(gift)], to: &ledger)
        see(&ledger)
        apply([offer(gift)], to: &ledger)
        #expect(card(ledger).indicator && ledger.pending.first?.seenAt != nil)
        ledger.dismissAll(at: now)
        #expect(!card(ledger).indicator)
    }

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

    @Test("an offer given another start, and one more, tells it until it is dismissed", arguments: [true, false])
    func movedStart(dismissed: Bool) {
        var ledger = NoticeLedger()
        for (step, delay) in [0, hour, 2 * hour].enumerated() {
            apply([offer(gift, startsIn: delay)], to: &ledger)
            #expect(ledger.notices.count == step + 1 && ledger.pending.count == (dismissed && step > 0 ? 0 : 1))
            see(&ledger)
            if dismissed { ledger.dismissAll(at: now) }
        }
    }

    @Test("withdrawn before anybody dismissed it and back again, it is told", arguments: [0, 3600], [true, false])
    func withdrawn(delay: TimeInterval, seen: Bool) {
        var ledger = NoticeLedger()
        apply([offer(gift)], to: &ledger)
        if seen { see(&ledger) }
        apply([], to: &ledger)
        #expect(ledger.pending.isEmpty)
        apply([offer(gift, startsIn: delay)], to: &ledger)
        #expect(ledger.pending.count == 1)
    }

    /// The sentence was another one for a while, and that is the one the
    /// person dismissed.
    @Test("replaced before anybody saw it and back again, it is told", arguments: ["More usage", "Another reset"])
    func replaced(headline: String) {
        var ledger = NoticeLedger()
        apply([offer(gift)], to: &ledger)
        apply([offer(VendorWords(headline: headline, text: nil, source: gift.source))], to: &ledger)
        ledger.dismissAll(at: now)
        apply([offer(gift)], to: &ledger)
        #expect(ledger.pending.map(\.words) == [gift])
    }

    @Test("two sentences by turns, one dismissed: only the other one is told")
    func byTurns() {
        var ledger = NoticeLedger()
        let second = VendorWords(headline: "Another free reset", text: nil, source: gift.source)
        apply([offer(gift)], to: &ledger)
        ledger.dismissAll(at: now)
        for _ in 0..<3 {
            apply([offer(second)], to: &ledger)
            #expect(ledger.pending.map(\.words) == [second])
            apply([offer(gift)], to: &ledger)
            #expect(ledger.pending.isEmpty)
        }
        #expect(ledger.notices.first?.dismissedResets?.count == 1)
    }

    @Test("another sign-in in the same home is told its own, and the first one not again")
    func signIns() {
        var ledger = NoticeLedger()
        apply([offer(gift)], to: &ledger, account: "a")
        ledger.dismissAll(at: now)
        apply([offer(gift)], to: &ledger, account: "b")
        #expect(ledger.pending.count == 1)
        ledger.dismissAll(at: now)
        for account in ["a", "b", "a"] {
            apply([offer(gift)], to: &ledger, account: account)
            #expect(ledger.pending.isEmpty && ledger.notices.count == 1)
        }
    }

    @Test("the next offer is told, also in the words of the one that is over")
    func nextOffer() {
        var ledger = NoticeLedger()
        apply([offer(gift)], to: &ledger)
        ledger.dismissAll(at: now)
        let end = offer(gift).endsAt
        let next = Promotion(label: "Up to 2x", startsAt: end, endsAt: end.addingTimeInterval(9 * 86400), words: gift)
        NoticeDetector.apply(promotions: [next], account: "a", now: end.addingTimeInterval(hour), into: &ledger)
        #expect(ledger.pending.map(\.occurredAt) == [end])
    }

    @Test("a record too old for anything else tells it, once, and takes nothing back")
    func oldRecord() {
        var ledger = NoticeLedger()
        apply([offer(plain), offer(nil)], to: &ledger, isRecent: false)
        #expect(ledger.notices.isEmpty)
        apply([offer(gift)], to: &ledger, isRecent: false)
        #expect(card(ledger).indicator && ledger.pending.count == 1)
        apply([], to: &ledger, isRecent: false)
        #expect(ledger.pending.count == 1)
        ledger.dismissAll(at: now)
        apply([offer(gift)], to: &ledger, isRecent: false)
        apply([offer(gift)], to: &ledger)
        #expect(ledger.pending.isEmpty)
    }

    /// Rows of the version before have no word about resets, and those of the
    /// one before that no sentence. Nobody was told loudly, so one of each is
    /// told once more.
    @Test("a file of an earlier version: told once, then never again", arguments: [true, false])
    func earlierFile(knewTheSentence: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "resets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var ledger = NoticeLedger(directory: folder)
        ledger.record(
            Notice(
                id: Notice.promotionID(profileID: "default", startsAt: offer(gift).startsAt), kind: "promotion",
                occurredAt: offer(gift).startsAt, seenAt: now, dismissedAt: now, recordedAt: now, subject: "Up to 2x",
                profileID: "default", expiresAt: offer(gift).endsAt, words: knewTheSentence ? gift : nil),
            now: now)
        apply([offer(gift)], to: &ledger)
        #expect(card(ledger).indicator && ledger.notices.count == 1)
        ledger.dismissAll(at: now)
        ledger = NoticeLedger(directory: folder)
        apply([offer(gift)], to: &ledger)
        #expect(ledger.pending.isEmpty)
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

    /// What an alert goes by: a key that appears is told, one that is gone is
    /// taken back.
    private func keys(_ ledger: NoticeLedger) -> [String] { card(ledger).items.compactMap(\.resetKey) }

    @Test("the notice carries the key while it is up, whatever told it")
    func digestKey() throws {
        let key = try #require(gift.resetKey(account: "a"))
        var ledger = NoticeLedger()
        apply([offer(plain)], to: &ledger)
        #expect(keys(ledger).isEmpty && ledger.pending.count == 1)
        apply([offer(gift)], to: &ledger, isRecent: false)
        #expect(keys(ledger) == [key])
        apply([], to: &ledger)
        #expect(keys(ledger).isEmpty)
        apply([offer(gift)], to: &ledger)
        #expect(keys(ledger) == [key])
        ledger.dismissAll(at: now)
        apply([offer(gift)], to: &ledger)
        #expect(keys(ledger).isEmpty)
        // The next sign-in in the same home has a row of the same id.
        apply([offer(gift)], to: &ledger, account: "b")
        #expect(keys(ledger) == [gift.resetKey(account: "b")])
    }

    /// Two accounts of two harnesses, neither in focus. One's record is too old
    /// for the offer's own line, so the notice is all there is.
    @Test("every account's reset is in the merged notices, focused or not")
    func mergedNotices() throws {
        var claude = NoticeLedger(), codex = NoticeLedger()
        apply([offer(gift)], to: &claude, profile: "ab12cd34", account: "a", isRecent: false)
        apply([offer(gift)], to: &claude, profile: "ef56ab78", account: "b")
        apply([offer(gift)], to: &codex, account: "c")
        func compose(_ claude: NoticeLedger, codexShown: Bool = true) -> LiveState {
            MeteringDigest.compose(
                harnesses: [
                    HarnessSection(provider: ClaudeProvider(), notices: claude.pending),
                    HarnessSection(provider: CodexProvider(), shown: codexShown, notices: codex.pending),
                ],
                sections: [], focused: nil, host: "daemon", pid: 1, appVersion: "0", systemAccent: nil,
                activeInterval: 300, appUpdate: nil, nextReprobeAt: nil, now: now)
        }
        let all = ["a", "b", "c"].map { gift.resetKey(account: $0) }
        let state = compose(claude)
        #expect(Set(state.pendingNotices()?.items.map(\.resetKey) ?? []) == Set(all))
        #expect(state.pendingNotices()?.items.allSatisfy { $0.words == gift && $0.note != nil } == true)
        #expect(state.engine.promotions == nil)
        // One account's dismissal is its own.
        claude.dismiss(id: try #require(claude.pending.first { $0.profileID == "ab12cd34" }).id)
        #expect(Set(compose(claude).pendingNotices()?.items.map(\.resetKey) ?? []) == Set(all.dropFirst()))
        let bytes = try LiveState.encoder().encode(state)
        #expect(try LiveState.decoder().decode(LiveState.self, from: bytes).pendingNotices() == state.pendingNotices())
    }
}
