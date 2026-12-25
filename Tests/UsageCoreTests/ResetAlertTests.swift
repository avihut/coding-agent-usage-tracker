import Foundation
import Testing

@testable import UsageCore

/// The macOS alert for an announced reset, against a macOS that only writes
/// down what it is told. Every text is invented.
@Suite("Reset alerts")
@MainActor
struct ResetAlertTests {
    final class Recorder: AlertDelivery {
        var answer: AlertPermission = .allowed
        var asked = 0
        var read = 0
        var shown: [Alert] = []
        /// Put back into Notification Center without a banner.
        var restored: [String] = []
        var standing: Set<String> = []
        var justSent: Set<String> = []
        var fails = false
        /// What happens while macOS is busy with an alert, or with the person.
        var whilePosting: (@MainActor () async -> Void)?
        var whileAsking: (@MainActor () async -> Void)?
        var whileScheduling: (@MainActor () async -> Void)?
        /// Calls macOS never answers. They end with the test.
        var hangs = false
        private var unanswered: [CheckedContinuation<Void, Never>] = []

        struct Failure: Error {}

        func answerAll() {
            unanswered.forEach { $0.resume() }
            unanswered = []
        }

        func permission() async -> AlertPermission {
            read += 1
            if hangs { await withCheckedContinuation { unanswered.append($0) } } else { await Task.yield() }
            return answer
        }

        func ask() async -> AlertPermission {
            asked += 1
            await whileAsking?()
            return answer
        }

        func post(_ alert: Alert) async throws {
            await Task.yield()
            await whilePosting?()
            if fails { throw Failure() }
            // Same id: macOS drops the one that waits.
            held[alert.id] = nil
            if alert.isQuiet { restored.append(alert.id) } else { shown.append(alert) }
            standing.insert(alert.id)
            justSent.insert(alert.id)
        }

        func delivered() async -> Set<String> {
            justSent = []
            return standing
        }
        func withdraw(_ ids: Set<String>) { standing.subtract(ids) }

        // MARK: What macOS holds for later

        var held: [String: PlannedAlert] = [:]
        var handedOver = 0
        /// Seconds this Mac has slept so far.
        var asleep: TimeInterval = 0
        /// How often it was asked what it holds.
        var looks = 0

        func schedule(_ planned: PlannedAlert) async throws {
            await Task.yield()
            await whileScheduling?()
            if fails { throw Failure() }
            held[planned.alert.id] = planned
            handedOver += 1
        }
        func waiting() async -> [PlannedAlert] {
            looks += 1
            return Array(held.values)
        }
        /// What was only just sent may still wait to be shown: gone with it.
        func cancel(_ ids: Set<String>) {
            ids.forEach { held[$0] = nil }
            standing.subtract(ids.intersection(justSent))
        }

        /// The clock moves on, and what falls due is shown.
        func run(to date: Date) {
            for planned in held.values.sorted(by: { $0.at < $1.at }) where planned.at <= date {
                held[planned.alert.id] = nil
                shown.append(planned.alert)
                standing.insert(planned.alert.id)
            }
        }
    }

    /// One Mac's alerts: a folder and settings of its own.
    @MainActor
    final class Bench {
        let folder = FileManager.default.temporaryDirectory.appending(path: "alerts-\(UUID().uuidString)")
        let suite = "alerts-test-\(UUID().uuidString)"
        let macOS = Recorder()
        private(set) var desk: AlertDesk

        var file: URL { folder.appending(path: "alerts.json") }

        init(isOn: Bool = true, startedAt: Date = .distantPast) {
            let defaults = UserDefaults(suiteName: suite)!
            if isOn { defaults.set(true, forKey: AlertDesk.onKey) }
            desk = AlertDesk(
                defaults: defaults, fileURL: folder.appending(path: "alerts.json"), delivery: macOS,
                startedAt: startedAt, calendar: { ResetWorld.calendar }, locale: ResetWorld.locale,
                uptime: { [macOS] in $0.timeIntervalSinceReferenceDate - macOS.asleep })
        }

        func restart(at date: Date = .distantPast) {
            desk = AlertDesk(
                defaults: UserDefaults(suiteName: suite)!, fileURL: file, delivery: macOS, startedAt: date,
                calendar: { ResetWorld.calendar }, locale: ResetWorld.locale,
                uptime: { [macOS] in $0.timeIntervalSinceReferenceDate - macOS.asleep })
        }

        func close() {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
    }

    private let gift = VendorWords(headline: "A free reset", text: "Use it by Friday.", source: "s")

    private func account(
        _ keys: [String]?, account: String = "default", name: String? = nil, startsAt: Date = .distantPast
    ) -> AlertAccount {
        AlertAccount(
            key: account, providerID: "claude", agentName: "Claude Code", serviceName: "Claude", name: name,
            announced: keys?.map { Announcement(key: $0, startsAt: startsAt, words: gift, note: "Our own line.") })
    }

    // MARK: - What it says

    @Test("our title, the account, the vendor's own sentence in quotes, and our own line last")
    func words() async {
        let bench = Bench()
        defer { bench.close() }
        await bench.desk.look(at: [account(["a"], name: "Client work")])
        #expect(bench.macOS.shown == [Alert(
            id: "reset|default|announced|a", title: "Claude announced a reset",
            subtitle: "Claude Code · Client work",
            body: "“A free reset\nUse it by Friday.”\nOur own line.",
            providerID: "claude")])
        #expect(ResetAlerts.news(for: [account(["a"])], told: .init()).map(\.alert.subtitle) == ["Claude Code"])
    }

    @Test("the whole sentence once, also when its headline was cut short")
    func wholeSentence() {
        #expect(VendorWords(headline: "One free reset", text: nil, source: "s").whole == "One free reset")
        #expect(VendorWords(headline: "One free…", text: "One free reset for all.", source: "s").whole
            == "One free reset for all.")
        #expect(VendorWords(headline: "And now…", text: "A free reset.", source: "s").whole
            == "And now…\nA free reset.")
    }

    @Test("an account is a nickname or a folder word, never an email")
    func names() {
        func name(_ nickname: String?, _ folder: String) -> String? {
            ProfileFacts.privateName(Profile(
                id: "ab12cd34", providerID: "claude", home: URL(filePath: "/tmp/\(folder)"),
                nickname: nickname, addedAt: Date()))
        }
        #expect(name("Client work", ".claude-personal") == "Client work")
        #expect(name(nil, ".claude-personal") == "personal")
        #expect(name("me@example.com", ".claude-personal") == "personal")
        #expect(name("me@example.com", ".claude-me@example.com") == nil)
        #expect(name("  ", ".claude") == nil)
    }

    @Test("the card names who announces, and only a provider that can read it has a name")
    func announcers() {
        #expect(HarnessResolution.standardProviders().compactMap(\.announcer) == ["Anthropic"])
    }

    // MARK: - Once

    @Test("once per account and key, also when it goes and comes back, and after a restart")
    func once() async {
        let bench = Bench()
        defer { bench.close() }
        for keys in [["a"], ["a"], [], ["a"]] { await bench.desk.look(at: [account(keys)]) }
        bench.restart()
        await bench.desk.look(at: [account(["a"])])
        #expect(bench.macOS.shown.count == 1)
        // Another sentence, or another sign-in, has another key.
        await bench.desk.look(at: [account(["b"])])
        #expect(bench.macOS.shown.map(\.id) == ["reset|default|announced|a", "reset|default|announced|b"])
    }

    @Test("a gap of less than a day never tells twice, however often it happens")
    func shortGap() async {
        let bench = Bench()
        defer { bench.close() }
        let start = PromotionTests.now
        func look(_ hours: Double, _ keys: [String]?) async {
            await bench.desk.look(at: [account(keys)], now: start.addingTimeInterval(hours * 3600))
        }
        await look(0, ["a"])
        await look(1, [])
        await look(24.9, ["a"])
        // The day begins anew: 40 hours after the first gap, 15 after this one.
        await look(26, [])
        bench.restart()
        await look(41, ["a"])
        // Not knowing, and an account that is hidden, are no gap at all.
        await look(42, nil)
        await bench.desk.look(at: [], now: start.addingTimeInterval(100 * 3600))
        await look(200, ["a"])
        #expect(bench.macOS.shown.count == 1)
        // The alert we took away each time is back where it was.
        #expect(bench.macOS.standing == ["reset|default|announced|a"] && bench.macOS.restored.count == 3)
    }

    @Test("an alert the person cleared away doesn't come back with its notice")
    func clearedByHand() async {
        let bench = Bench()
        defer { bench.close() }
        await bench.desk.look(at: [account(["a"])])
        bench.macOS.standing = []
        await bench.desk.look(at: [account([])])
        await bench.desk.look(at: [account(["a"])])
        #expect(bench.macOS.shown.count == 1 && bench.macOS.standing.isEmpty)
    }

    @Test("gone for a day, the same words are a later offer and told again", arguments: [true, false])
    func laterOffer(isOpen: Bool) async {
        let bench = Bench()
        defer { bench.close() }
        let start = PromotionTests.now
        func look(_ hours: Double, _ keys: [String]) async {
            await bench.desk.look(at: [account(keys)], now: start.addingTimeInterval(hours * 3600))
        }
        await look(0, ["a"])
        await look(10, [])
        // Seen once without it, then either watched on or closed for days.
        if isOpen { for hour in 11..<60 { await look(Double(hour), []) } } else { bench.restart() }
        await look(60, ["a"])
        await look(61, ["a"])
        #expect(bench.macOS.shown.count == 2)
    }

    @Test("the same words are told again for an offer that began after the last one was told")
    func nextOffer() async {
        let bench = Bench()
        defer { bench.close() }
        let start = PromotionTests.now
        func look(_ hours: Double, _ keys: [String], startsAt: Double) async {
            await bench.desk.look(
                at: [account(keys, startsAt: start.addingTimeInterval(startsAt * 3600))],
                now: start.addingTimeInterval(hours * 3600))
        }
        await look(1, ["a"], startsAt: 0)
        // Paused, then on again: the same offer.
        await look(2, [], startsAt: 0)
        await look(3, ["a"], startsAt: 0)
        #expect(bench.macOS.shown.count == 1)
        // One right after the other.
        await look(6, ["a"], startsAt: 5)
        await look(7, ["a"], startsAt: 5)
        #expect(bench.macOS.shown.count == 2)
        // The app was closed from before the end to after the next start.
        bench.restart()
        await look(50, ["a"], startsAt: 49)
        await look(51, ["a"], startsAt: 49)
        #expect(bench.macOS.shown.count == 3)
    }

    @Test("an offer listed ahead of its start is told once, and once more when it has begun")
    func startsLater() async {
        let bench = Bench()
        defer { bench.close() }
        let start = PromotionTests.now
        func look(_ minutes: Double) async {
            await bench.desk.look(
                at: [account(["a"], startsAt: start.addingTimeInterval(3600))],
                now: start.addingTimeInterval(minutes * 60))
        }
        for minutes in stride(from: 0.0, to: 60, by: 3) { await look(minutes) }
        #expect(bench.macOS.shown.count == 1)
        for minutes in stride(from: 60.0, to: 120, by: 3) { await look(minutes) }
        #expect(bench.macOS.shown.count == 2)
    }

    @Test("a clock set back to before the offer's start doesn't repeat it at every look")
    func clockSetBack() async {
        let bench = Bench()
        defer { bench.close() }
        let start = PromotionTests.now
        func look(_ hours: Double) async {
            await bench.desk.look(
                at: [account(["a"], startsAt: start)], now: start.addingTimeInterval(hours * 3600))
        }
        await look(5)
        for hours in [-3, -2, -1.5, -1] { await look(hours) }
        #expect(bench.macOS.shown.count == 1)
    }

    @Test("a clock that was once a year ahead doesn't hold the next offer back")
    func wrongClock() async {
        let bench = Bench()
        defer { bench.close() }
        let start = PromotionTests.now
        await bench.desk.look(at: [account(["a"])], now: start)
        await bench.desk.look(at: [account([])], now: start.addingTimeInterval(365 * 86400))
        await bench.desk.look(at: [account([])], now: start.addingTimeInterval(3600))
        await bench.desk.look(at: [account(["a"])], now: start.addingTimeInterval(3 * 86400))
        #expect(bench.macOS.shown.count == 2)
        // Told in that year, and the next offer begins today.
        let next = start.addingTimeInterval(5 * 86400)
        await bench.desk.look(at: [account(["b"])], now: start.addingTimeInterval(365 * 86400))
        await bench.desk.look(at: [account(["b"])], now: start.addingTimeInterval(4 * 86400))
        await bench.desk.look(at: [account(["b"], startsAt: next)], now: next.addingTimeInterval(60))
        #expect(bench.macOS.shown.count == 4)
    }

    @Test("an offer that ended while alerts were off or refused is forgotten too")
    func endedWhileOff() async {
        let bench = Bench()
        defer { bench.close() }
        let start = PromotionTests.now
        await bench.desk.look(at: [account(["a"])], now: start)
        await bench.desk.setOn(false)
        await bench.desk.look(at: [account([])], now: start.addingTimeInterval(3600))
        await bench.desk.look(at: [account(["a"])], now: start.addingTimeInterval(3 * 86400))
        await bench.desk.setOn(true)
        #expect(bench.macOS.shown.count == 2)
    }

    @Test("two accounts are told each, one that has none isn't")
    func accounts() async {
        let bench = Bench()
        defer { bench.close() }
        await bench.desk.look(at: [
            account(["a"]), account(["a"], account: "ab12cd34"), account([], account: "ef56ab78"),
        ])
        #expect(Set(bench.macOS.shown.map(\.id))
            == ["reset|default|announced|a", "reset|ab12cd34|announced|a"])
    }

    @Test("two digests at the same moment tell it once")
    func atOnce() async {
        let bench = Bench()
        defer { bench.close() }
        let accounts = [account(["a"])], desk = bench.desk
        async let first: Void = desk.look(at: accounts)
        async let second: Void = desk.look(at: accounts)
        _ = await (first, second)
        #expect(bench.macOS.shown.count == 1)
    }

    @Test("one announcement in two notices is told once")
    func twoNotices() async {
        let bench = Bench()
        defer { bench.close() }
        await bench.desk.look(at: [account(["a", "a"])])
        #expect(bench.macOS.shown.count == 1)
    }

    @Test("a call macOS never answers doesn't silence the alerts for good")
    func neverAnswered() async {
        let bench = Bench()
        defer { bench.close() }
        let start = PromotionTests.now, desk = bench.desk, accounts = [account(["a"])]
        bench.macOS.hangs = true
        let first = Task { await desk.look(at: accounts, now: start) }
        while bench.macOS.read == 0 { await Task.yield() }
        bench.macOS.hangs = false
        await desk.look(at: accounts, now: start.addingTimeInterval(60))
        #expect(bench.macOS.shown.isEmpty)
        await desk.look(at: accounts, now: start.addingTimeInterval(601))
        #expect(bench.macOS.shown.count == 1)
        // The answer comes after all: nothing is said twice.
        bench.macOS.answerAll()
        await first.value
        await desk.look(at: accounts, now: start.addingTimeInterval(602))
        #expect(bench.macOS.shown.count == 1)
    }

    @Test("a memory that couldn't be written is written at the next look")
    func unwritable() async throws {
        let bench = Bench()
        defer { bench.close() }
        // A file where the folder should be.
        try Data().write(to: bench.folder)
        await bench.desk.look(at: [account(["a"])])
        #expect(bench.macOS.shown.count == 1)
        try FileManager.default.removeItem(at: bench.folder)
        await bench.desk.look(at: [account(["a"])])
        bench.restart()
        await bench.desk.look(at: [account(["a"])])
        #expect(bench.macOS.shown.count == 1)
    }

    @Test("a broken file tells again, and the file never holds the sentence")
    func file() async throws {
        let bench = Bench()
        defer { bench.close() }
        await bench.desk.look(at: [account(["a"])])
        let text = try String(contentsOf: bench.file, encoding: .utf8)
        #expect(text.contains("\"a\"") && !text.contains("reset") && !text.contains("Friday"))
        try Data("not json".utf8).write(to: bench.file)
        bench.restart()
        await bench.desk.look(at: [account(["a"])])
        #expect(bench.macOS.shown.count == 2)
    }

    @Test("macOS doesn't take it: tried again, without repeating the one it took")
    func failure() async {
        let bench = Bench()
        defer { bench.close() }
        bench.macOS.fails = true
        await bench.desk.look(at: [account(["a"])])
        bench.macOS.fails = false
        await bench.desk.look(at: [account(["a", "b"])])
        await bench.desk.look(at: [account(["a", "b"])])
        #expect(bench.macOS.shown.count == 2)
    }

    // MARK: - Taken back

    @Test("gone from the panel, gone from Notification Center; not knowing takes nothing back")
    func takenBack() async {
        let bench = Bench()
        defer { bench.close() }
        await bench.desk.look(at: [account(["a", "b"]), account(["a"], account: "ab12cd34")])
        #expect(bench.macOS.standing.count == 3)
        await bench.desk.look(at: [account(nil), account([], account: "ab12cd34")])
        #expect(bench.macOS.standing.count == 3)
        await bench.desk.look(at: [account(["b"])])
        #expect(bench.macOS.standing == ["reset|default|announced|b"])
        // Dismissed while the app was closed.
        bench.restart()
        await bench.desk.readPermission()
        #expect(bench.macOS.standing.count == 1)
        await bench.desk.look(at: [account([])])
        #expect(bench.macOS.standing.isEmpty)
    }

    @Test("dismissed while macOS was still taking the alert: it doesn't stay")
    func dismissedMeanwhile() async {
        let bench = Bench()
        defer { bench.close() }
        let desk = bench.desk, none = [account([])]
        await desk.look(at: none)
        bench.macOS.whilePosting = { await desk.look(at: none) }
        await desk.look(at: [account(["a"])])
        #expect(bench.macOS.shown.count == 1 && bench.macOS.standing.isEmpty)
    }

    // MARK: - The switch and macOS's answer

    @Test("a digest that lands while macOS's question is open is told once it is answered")
    func whileAsking() async {
        let bench = Bench(isOn: false)
        defer { bench.close() }
        let desk = bench.desk, accounts = [account(["a"])]
        bench.macOS.answer = .notAsked
        bench.macOS.whileAsking = {
            await desk.look(at: accounts)
            #expect(desk.isOn && desk.permission == .notAsked && bench.macOS.shown.isEmpty)
            bench.macOS.answer = .allowed
        }
        await desk.setOn(true)
        #expect(bench.macOS.shown.count == 1 && bench.macOS.asked == 1)
        await desk.look(at: accounts)
        #expect(bench.macOS.shown.count == 1)
    }

    @Test("off by default, and nothing asks but the click; what runs then is told")
    func asksOnlyOnClick() async {
        let bench = Bench(isOn: false)
        defer { bench.close() }
        await bench.desk.look(at: [account(["a"])])
        bench.restart()
        await bench.desk.look(at: [account(["a"])])
        await bench.desk.readPermission()
        #expect(bench.macOS.asked == 0 && bench.macOS.shown.isEmpty)
        await bench.desk.setOn(true)
        #expect(bench.macOS.asked == 1 && bench.macOS.shown.count == 1)
        await bench.desk.setOn(false)
        await bench.desk.look(at: [account(["b"])])
        #expect(bench.macOS.shown.count == 1)
        #expect(UserDefaults(suiteName: bench.suite)?.bool(forKey: "alertsOn") == false)
    }

    @Test("a refusal sends nothing and marks nothing as told", arguments: [
        AlertPermission.refused, .notAsked,
    ])
    func refused(answer: AlertPermission) async {
        let bench = Bench()
        defer { bench.close() }
        bench.macOS.answer = answer
        await bench.desk.look(at: [account(["a"])])
        #expect(bench.desk.isOn && bench.desk.permission == answer && bench.macOS.shown.isEmpty)
        bench.macOS.answer = .allowed
        await bench.desk.readPermission()
        #expect(bench.macOS.shown.count == 1 && bench.macOS.asked == 0)
    }

    @Test("with no news macOS isn't even asked for its answer")
    func quiet() async {
        let bench = Bench()
        defer { bench.close() }
        for _ in 0..<3 { await bench.desk.look(at: [account([])]) }
        #expect(bench.macOS.read == 0)
    }

    @Test("a picture's desk can't ask, send or change")
    func picture() async {
        let desk = AlertDesk(pictured: true, permission: .refused)
        await desk.setOn(false)
        await desk.look(at: [account(["a"])])
        await desk.readPermission()
        #expect(desk.isOn && desk.permission == .refused)
    }

    // MARK: - From the digest's notices

    @Test("an account's announced resets are its pending notices about one")
    func input() throws {
        var ledger = NoticeLedger()
        let now = PromotionTests.now
        func announce(to profile: String, signedIn account: String) {
            NoticeDetector.apply(
                promotions: [Promotion(
                    label: "Up to 2x", startsAt: PromotionTests.offer.startsAt,
                    endsAt: PromotionTests.offer.endsAt, words: gift)],
                account: account, now: now, into: &ledger, profileID: profile)
        }
        announce(to: "default", signedIn: "one")
        announce(to: "ab12cd34", signedIn: "two")
        func card() -> NoticesCard {
            NoticePhrasing.card(pending: ledger.pending, serviceName: "Claude", now: now)
        }
        #expect(card().announcements(to: "default").map(\.words) == [gift])
        #expect(card().announcements(to: "default").map(\.startsAt) == [PromotionTests.offer.startsAt])
        #expect(card().announcements(to: "ab12cd34").count == 1)
        #expect(card().announcements(to: "ef56ab78").isEmpty)

        // Somebody else signs in to the same home: a reset of their own.
        let first = card().announcements(to: "default").map(\.key)
        announce(to: "default", signedIn: "one")
        #expect(card().announcements(to: "default").map(\.key) == first)
        announce(to: "default", signedIn: "three")
        let second = card().announcements(to: "default").map(\.key)
        #expect(first.count == 1 && second.count == 1 && first != second)

        ledger.dismissAll(at: now)
        #expect(card().announcements(to: "default").isEmpty)

        // Any other offer, however it is worded, is no reset.
        var other = NoticeLedger()
        NoticeDetector.apply(
            promotions: [Promotion(
                label: "Up to 2x", startsAt: PromotionTests.offer.startsAt, endsAt: PromotionTests.offer.endsAt,
                words: VendorWords(headline: "More usage for you", text: nil, source: "s"))],
            now: now, into: &other, profileID: "default")
        #expect(NoticePhrasing.card(pending: other.pending, serviceName: "Claude", now: now)
            .announcements(to: "default").isEmpty)
    }
}
