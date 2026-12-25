import Foundation
import Testing

@testable import UsageCore

/// The alert where the account's own list of saved resets is asked for: from
/// the answers and failures through the notice and the digest's card to the
/// desk, as the engine and the app run it. Hours count from a Friday. Every
/// value is invented.
extension ResetAlertTests {
    /// What the look at the list brought just before.
    private enum Poll {
        case list(Int)
        /// This many of one kind and one of another.
        case listAndWeekly(Int)
        case noConnection
        /// Nobody has asked yet.
        case nothing
    }

    @MainActor
    private final class Account {
        static let reset = VendorWords(headline: "A thank-you", text: "You get a limit reset.", source: "s")
        static let another = VendorWords(headline: "One more", text: "Here is a second reset.", source: "s")
        static let plain = VendorWords(headline: "More usage", text: "Limits are higher.", source: "s")

        let bench = Bench()
        let resets: SavedResetsLedger
        private var ledger = NoticeLedger()
        private let start = PromotionTests.now
        private let owner = SavedResetsLedger.owner(of: "u|o")
        /// What the offer says now. It stays the same offer.
        var words = Account.reset

        init() {
            resets = SavedResetsLedger(directory: bench.folder.appending(path: "resets"), now: start)
        }

        var told: Int { bench.macOS.shown.count }
        var isStanding: Bool { !bench.macOS.standing.isEmpty }
        var note: String? { card.items.first { $0.resetKey != nil }?.note }
        private(set) var card = NoticesCard(indicator: false, pendingCount: 0, items: [])

        private func held(_ count: Int) -> [SavedReset] {
            count == 0 ? [] : [SavedReset(kind: .session, count: count, endsAt: start + 60 * 86400)]
        }

        /// The titles of the loud rows in the panel.
        var loud: [String] { card.items.filter(\.lightsMenuBarDot).map(\.title) }

        func look(at hour: Double, _ poll: Poll) async {
            let now = start + hour * 3600
            switch poll {
            case .list(let count): resets.land(.known(held(count)), for: owner, at: now)
            case .listAndWeekly(let count):
                resets.land(
                    .known(held(count) + [SavedReset(kind: .weekly, count: 1, endsAt: start + 60 * 86400)]),
                    for: owner, at: now)
            case .noConnection: resets.noteOrdinary(.network, for: owner, at: now)
            case .nothing: break
            }
            let offer = Promotion(
                label: "Up to 2x", startsAt: start - 3600, endsAt: start + 30 * 86400, words: words)
            NoticeDetector.apply(promotions: [offer], account: "u|o", now: now, into: &ledger)
            let status = SavedResetsStatus(
                SavedResetsInput(
                    words: ResetWorld.words, owner: owner, answer: resets.answers[owner] ?? .init(),
                    times: resets.times[owner]),
                now: now)
            NoticeDetector.apply(savedResets: status, now: now, into: &ledger, calendar: ResetWorld.calendar)
            NoticeDetector.compare(
                announcedWith: resets.answers[owner] ?? .init(), isStuck: resets.isStuck(owner, at: now),
                now: now, into: &ledger)
            card = NoticePhrasing.card(pending: ledger.pending, serviceName: "Claude", now: now)
            let announced = card.announcements(to: "default")
            #expect(announced.count == (words.speaksOfReset ? 1 : 0))
            await bench.desk.look(
                at: [AlertAccount(
                    key: "default", providerID: "claude", agentName: "Claude Code", serviceName: "Claude",
                    name: nil, announced: announced, saved: status, asksForSaved: true)],
                now: now)
        }
    }

    private func onAccount(_ body: (Account) async throws -> Void) async rethrows {
        let account = Account()
        defer { account.bench.close() }
        try await body(account)
    }

    @Test("held back for the list, then listed: the list tells it, once")
    func heldBackThenListed() async {
        await onAccount { account in
            await account.look(at: 0, .nothing)
            #expect(account.told == 0)
            for hour in [0.1, 1, 30] { await account.look(at: hour, .list(2)) }
            #expect(account.told == 1 && account.isStanding)
            #expect(account.bench.macOS.shown.map(\.title) == ["2 session resets available"])
            #expect(account.note == "Your saved resets are listed under the limits.")
            #expect(account.loud == ["2 session resets available · Claude"])
        }
    }

    @Test("held back, and no clear answer for two hours: told once")
    func heldBackInVain() async {
        await onAccount { account in
            for hour in [0.0, 1, 1.9] { await account.look(at: hour, .noConnection) }
            #expect(account.told == 0)
            for hour in [2.0, 3, 40] { await account.look(at: hour, .noConnection) }
            #expect(account.told == 1)
            #expect(account.bench.macOS.shown.first?.body
                .hasSuffix("This app can't see whether you still have it.") == true)
        }
    }

    @Test("told, then used, then no answer for a day and more: it doesn't come back",
          arguments: [6.0, 100])
    func usedIsNotToldAgain(quietUntil: Double) async {
        await onAccount { account in
            await account.look(at: 0, .list(1))
            #expect(account.told == 1)
            // Quiet for days isn't gone either.
            for hour in stride(from: 5, through: quietUntil, by: 1) { await account.look(at: hour, .list(0)) }
            #expect(!account.isStanding)
            account.bench.restart()
            for hour in stride(from: quietUntil + 1, through: quietUntil + 60, by: 1) {
                await account.look(at: hour, .noConnection)
            }
            #expect(account.told == 1 && account.bench.macOS.restored.isEmpty && !account.isStanding)
            #expect(account.loud.isEmpty)
        }
    }

    // MARK: - Announced loudly, and the list answers late

    @Test("one new reset: it takes the announcement's place without a banner, and leaves once it is used")
    func lateOne() async {
        await onAccount { account in
            for hour in [0.0, 1, 2] { await account.look(at: hour, .noConnection) }
            #expect(account.told == 1)
            for hour in [3.0, 4] { await account.look(at: hour, .list(1)) }
            #expect(account.told == 1 && account.bench.macOS.restored.count == 1)
            #expect(account.bench.macOS.standing == Set(account.bench.macOS.restored))
            #expect(account.loud == ["Session reset available · Claude"])
            await account.look(at: 5, .list(0))
            #expect(!account.isStanding)
            for hour in stride(from: 6.0, through: 60, by: 1) { await account.look(at: hour, .noConnection) }
            #expect(account.told == 1 && !account.isStanding)
        }
    }

    @Test("two new ones: both have a banner, because the announced one can't be told apart")
    func lateTwo() async {
        await onAccount { account in
            for hour in [0.0, 1, 2] { await account.look(at: hour, .noConnection) }
            for hour in [3.0, 4] { await account.look(at: hour, .listAndWeekly(1)) }
            #expect(account.told == 3 && account.bench.macOS.restored.isEmpty)
            #expect(account.bench.macOS.standing.count == 2)
        }
    }

    @Test("a reset the list had for days isn't the announced one")
    func nothingNew() async {
        await onAccount { account in
            account.words = Account.plain
            await account.look(at: 0, .list(1))
            account.words = Account.reset
            await account.look(at: 48, .nothing)
            await account.look(at: 48.1, .list(1))
            #expect(account.told == 1, "the one it had")
            #expect(account.note == "Claude's list for this account shows no new one. Those you have are listed under the limits.")
            await account.look(at: 49, .listAndWeekly(1))
            #expect(account.told == 2 && account.note == "Your saved resets are listed under the limits.")
        }
    }

    @Test("the list had it just before the announcement: told once")
    func listedFirst() async {
        await onAccount { account in
            account.words = Account.plain
            await account.look(at: 0, .list(1))
            account.words = Account.reset
            for hour in [2.0, 3] { await account.look(at: hour, .list(1)) }
            #expect(account.told == 1)
        }
    }

    @Test("not listed, and listed later: told")
    func listedLater() async {
        await onAccount { account in
            await account.look(at: 0, .nothing)
            for hour in [0.1, 20, 40] { await account.look(at: hour, .list(0)) }
            #expect(account.told == 0)
            for hour in [41.0, 42] { await account.look(at: hour, .list(1)) }
            #expect(account.told == 1 && account.isStanding)
        }
    }

    // MARK: - Friday to Monday

    @Test("the Mac off over the weekend, a clear answer soon after wake: no banner")
    func weekend() async {
        await onAccount { account in
            await account.look(at: 0, .list(0))
            // The connection went first, then the lid.
            for hour in [0.5, 1, 2.6] { await account.look(at: hour, .noConnection) }
            await account.look(at: 64, .nothing)
            // Wi-Fi isn't up yet.
            await account.look(at: 64.05, .noConnection)
            #expect(account.told == 0 && !account.card.indicator)
            for hour in [64.1, 70] { await account.look(at: hour, .list(0)) }
            #expect(account.told == 0 && !account.card.indicator)
        }
    }

    @Test("the same, and no connection for two hours: told once")
    func weekendWithoutConnection() async {
        await onAccount { account in
            await account.look(at: 0, .list(0))
            await account.look(at: 0.5, .noConnection)
            await account.look(at: 64, .nothing)
            for hour in [64.05, 65, 66] { await account.look(at: hour, .noConnection) }
            #expect(account.told == 0)
            for hour in [66.05, 67] { await account.look(at: hour, .noConnection) }
            #expect(account.told == 1)
        }
    }

    // MARK: - New words in a running offer

    @Test("a reset announced in a running offer isn't judged by an answer from before", arguments: [
        true, false,
    ])
    func newWords(toldBefore: Bool) async {
        await onAccount { account in
            account.words = toldBefore ? Account.reset : Account.plain
            await account.look(at: 0, .list(toldBefore ? 1 : 0))
            await account.look(at: 5, .list(0))
            let before = account.told
            #expect(before == (toldBefore ? 1 : 0))
            account.words = Account.another
            await account.look(at: 5.5, .nothing)
            // Held back, and nobody says that the list doesn't show it.
            #expect(account.told == before)
            #expect(account.note == "This app can't see whether you still have it.")
            for hour in [6.0, 7] { await account.look(at: hour, .list(1)) }
            #expect(account.told == before + 1)
        }
    }

    @Test("the two hours count from the new words, not from the offer")
    func newWordsInVain() async {
        await onAccount { account in
            account.words = Account.plain
            await account.look(at: 0, .list(0))
            account.words = Account.another
            for hour in [5.0, 6, 6.9] { await account.look(at: hour, .noConnection) }
            #expect(account.told == 0)
            for hour in [7.0, 8] { await account.look(at: hour, .noConnection) }
            #expect(account.told == 1)
        }
    }

    // MARK: - An older digest

    @Test("a digest from before the difference: no `quiet` is loud, no key is no announcement")
    func olderDigest() async throws {
        func announcements(_ card: NoticesCard, without field: String) throws -> [Announcement] {
            var object = try #require(
                JSONSerialization.jsonObject(with: LiveState.encoder().encode(card)) as? [String: Any])
            object["items"] = (object["items"] as? [[String: Any]])?.map { $0.filter { $0.key != field } }
            return try LiveState.decoder()
                .decode(NoticesCard.self, from: JSONSerialization.data(withJSONObject: object))
                .announcements(to: "default")
        }
        try await onAccount { account in
            await account.look(at: 0, .list(1))
            let loud = try announcements(account.card, without: "quiet")
            #expect(loud.map(\.isQuiet) == [false])
            await account.look(at: 1, .list(0))
            #expect(account.card.announcements(to: "default").map(\.isQuiet) == [true])
            let keyless = try announcements(account.card, without: "resetKey")
            #expect(keyless.isEmpty)
        }
    }
}
