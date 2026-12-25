import Foundation
import Testing

@testable import UsageCore

/// The macOS alerts about an account's own saved resets, against a macOS that
/// only writes down what it is told. All dates and accounts are invented.
@Suite("Saved resets: alerts")
@MainActor
struct SavedResetAlertsTests {
    private typealias World = ResetWorld

    /// A Mac, its clock and what the account's list holds.
    @MainActor
    private final class Life {
        let bench: ResetAlertTests.Bench
        var macOS: ResetAlertTests.Recorder { bench.macOS }
        var now: Date
        var resets: [SavedReset]
        /// When the list was last read; follows the clock while `isChecking`.
        var checkedAt: Date
        var isChecking = true
        var owner: String? = "owner-a"
        var isSwitchOn = true
        var isShown = true
        var announced: [Announcement]? = []
        /// Nil: the digest has no field for them.
        var hasField = true

        init(_ resets: [SavedReset], at start: String = "2026-12-28 10:00", isOn: Bool = true) {
            now = World.at(start)
            checkedAt = now
            self.resets = resets
            bench = ResetAlertTests.Bench(isOn: isOn, startedAt: now)
        }

        var account: AlertAccount {
            World.account(
                hasField ? World.status(
                    resets, checkedAt: checkedAt, failingSince: isChecking ? nil : checkedAt.addingTimeInterval(60),
                    owner: isSwitchOn ? owner : nil, now: now) : nil,
                isOn: isSwitchOn, name: "Client work", announced: announced)
        }

        /// What the app does with a digest at that time.
        func look(at text: String? = nil) async {
            if let text { now = World.at(text) }
            macOS.run(to: now)
            await lookLate()
        }

        /// The same, with macOS not having shown what fell due.
        func lookLate(at text: String? = nil) async {
            if let text { now = World.at(text) }
            if isChecking { checkedAt = now }
            await bench.desk.look(at: isShown ? [account] : [], now: now)
        }

        var titles: [String] { macOS.shown.map(\.title) }
        var planned: [String] { macOS.held.values.sorted { $0.at < $1.at }.map { World.stamp($0.at) } }
        func close() { bench.close() }
    }

    private let all = ["Jan 7 14:15", "Jan 9 14:15", "Jan 10 11:15"]

    // MARK: - Once, and before the end

    @Test("told once, then reminded three times, each in place of the one before")
    func wholeLife() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        #expect(life.macOS.shown == [Alert(
            id: life.macOS.shown[0].id, title: "Weekly reset available", subtitle: "Claude Code · Client work",
            body: "Use it until Sunday, Jan 10 at 14:15. It clears your weekly limit.", providerID: "claude")])
        #expect(life.planned == all)
        #expect(Set(life.macOS.held.keys).isDisjoint(with: life.macOS.standing))
        var most = 0
        for day in ["2026-12-29", "2027-01-05", "2027-01-07", "2027-01-08", "2027-01-09"] {
            for hour in ["09:00", "14:20", "23:50"] {
                await life.look(at: "\(day) \(hour)")
                most = max(most, life.macOS.standing.count)
            }
        }
        await life.look(at: "2027-01-10 11:20")
        #expect(life.titles == ["Weekly reset available"] + Array(repeating: "Weekly reset ends soon", count: 3))
        #expect(most == 1 && life.macOS.standing.count == 1 && life.planned.isEmpty)
        // Over: nothing stands, and the file has forgotten it.
        await life.look(at: "2027-01-10 14:15")
        #expect(life.macOS.standing.isEmpty)
        #expect(!((try? String(contentsOf: life.bench.file, encoding: .utf8)) ?? "").contains("\"code\""))
    }

    @Test("nothing is said between the telling and three days before the end")
    func quietMonths() async {
        let life = Life([World.fable()])
        defer { life.close() }
        await life.look()
        for day in 1...31 { await life.look(at: String(format: "2027-01-%02d 12:00", day)) }
        #expect(life.titles == ["Fable reset available"])
        // Nothing changed, so nothing was handed over again but the text of a
        // reminder that would find its answer more than a day old.
        #expect(life.planned == ["Feb 11 14:15", "Feb 13 14:15", "Feb 14 11:15"])
        life.bench.restart(at: life.now)
        await life.look()
        #expect(life.titles.count == 1)
    }

    @Test("the names carry no email, no count and no owner")
    func ids() async throws {
        let life = Life([World.weekly(2)])
        defer { life.close() }
        await life.look()
        let end = Int(World.weeklyEnd.timeIntervalSince1970) / 60
        let id = life.macOS.shown[0].id
        #expect(id.wholeMatch(of: /reset\|default\|saved\|[0-9a-f]{16}\|(\d+)\|new/)?.1 == "\(end)")
        #expect(Set(life.macOS.held.keys.map { String($0.split(separator: "|").last!) }) == ["72h", "24h", "3h"])
        #expect(!id.contains("owner-a"))
        let file = try String(contentsOf: life.bench.file, encoding: .utf8)
        // What the reset is, as in `notices.json` beside it; never whose.
        #expect(!file.contains("Client work") && file.contains("weekly"))
    }

    // MARK: - Which one it is

    @Test("fewer is no news and the reminders follow; one more is")
    func counts() async {
        let life = Life([World.weekly(2)])
        defer { life.close() }
        await life.look()
        life.resets = [World.weekly(1)]
        await life.look(at: "2026-12-29 10:00")
        #expect(life.titles == ["2 weekly resets available"])
        #expect(Set(life.macOS.held.values.map(\.alert.title)) == ["Weekly reset ends soon"])
        life.resets = [World.weekly(2)]
        await life.look(at: "2026-12-30 10:00")
        #expect(life.titles == ["2 weekly resets available", "2 weekly resets available"])
    }

    @Test("a stamp that wobbles is the same reset; one that moves is another")
    func ends() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        let ids = Set(life.macOS.held.keys)
        for wobble in [-1.0, 0.4, 59] {
            life.resets = [World.weekly(end: World.weeklyEnd + wobble)]
            await life.look()
        }
        #expect(life.titles.count == 1 && Set(life.macOS.held.keys) == ids)
        life.resets = [World.weekly(end: World.weeklyEnd + 86400)]
        await life.look(at: "2026-12-29 10:00")
        #expect(life.titles.count == 2 && life.planned == ["Jan 8 14:15", "Jan 10 14:15", "Jan 11 11:15"])
        #expect(life.macOS.standing.count == 1)
    }

    @Test("a model that can't be named for a while is the same reset")
    func unnamed() async {
        let life = Life([World.fable(), World.weekly(end: World.fableEnd)])
        defer { life.close() }
        await life.look()
        let ids = Set(life.macOS.held.keys)
        life.resets = [
            SavedReset(kind: .unknown, count: 1, endsAt: World.fableEnd), World.weekly(end: World.fableEnd),
        ]
        await life.look(at: "2026-12-29 10:00")
        life.resets = [World.fable(), World.weekly(end: World.fableEnd)]
        await life.look(at: "2026-12-30 10:00")
        #expect(life.titles.sorted() == ["Fable reset available", "Weekly reset available"])
        #expect(Set(life.macOS.held.keys) == ids && ids.count == 6)
    }

    @Test("an answer older than the last one changes nothing")
    func olderAnswer() async {
        let life = Life([])
        defer { life.close() }
        await life.look()
        // A digest that another host left behind.
        life.isChecking = false
        life.checkedAt = life.now - 3600
        life.resets = [World.weekly()]
        await life.look()
        #expect(life.titles.isEmpty && life.planned.isEmpty)
    }

    @Test("without an end: told once, never reminded")
    func endless() async {
        let life = Life([World.weekly(end: nil)])
        defer { life.close() }
        for day in 1...28 { await life.look(at: String(format: "2027-02-%02d 12:00", day)) }
        #expect(life.titles == ["Weekly reset available"] && life.planned.isEmpty)
        #expect(life.macOS.standing.count == 1)
    }

    // MARK: - What cancels

    @Test("a clear answer without it takes back what waits and what stands")
    func used() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        await life.look(at: "2027-01-07 14:20")
        life.resets = []
        await life.look(at: "2027-01-08 10:00")
        #expect(life.planned.isEmpty && life.macOS.standing.isEmpty)
        await life.look(at: "2027-01-10 11:20")
        #expect(life.titles == ["Weekly reset available", "Weekly reset ends soon"])
    }

    @Test("no clear answer: all three come, and say when the list was checked", arguments: ["refused", "nothing"])
    func unanswered(why: String) async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look(at: "2027-01-06 09:10")
        if why == "nothing" { life.hasField = false } else { life.isChecking = false }
        for time in ["07 14:20", "09 14:20", "10 11:20"] { await life.look(at: "2027-01-\(time)") }
        #expect(life.titles.count == 4)
        for alert in life.macOS.shown.dropFirst() {
            #expect(alert.body == "It's gone after Sunday, Jan 10 at 14:15. Last checked on Wednesday, Jan 6 at 09:10, so you may have used it already.")
        }
    }

    @Test("`waiting` cancels nothing: it stands for an old none too")
    func waiting() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        let status = SavedResetsStatus(state: .waiting, owner: "owner-a")
        await life.bench.desk.look(at: [World.account(status)], now: life.now + 60)
        #expect(life.planned == all && life.macOS.standing.count == 1)
    }

    @Test("the person's own switch forgets at once, also in the file")
    func switchedOff() async throws {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        life.isSwitchOn = false
        await life.look()
        #expect(life.planned.isEmpty && life.macOS.standing.isEmpty)
        #expect(try !String(contentsOf: life.bench.file, encoding: .utf8).contains("\"code\""))
    }

    @Test("an account deleted with its data leaves nothing: not at macOS, not in the file")
    func deleted() async throws {
        let life = Life([World.weekly()])
        defer { life.close() }
        life.announced = [Announcement(
            key: "k", startsAt: .distantPast, words: VendorWords(headline: "A free reset", text: nil, source: "s"))]
        await life.look()
        #expect(life.macOS.standing.count == 2 && life.planned == all)
        await life.bench.desk.forget(account: "default", now: life.now)
        #expect(life.planned.isEmpty && life.macOS.standing.isEmpty && life.titles.count == 2)
        #expect(try !String(contentsOf: life.bench.file, encoding: .utf8).contains("default"))
    }

    @Test("somebody else signed in, or nobody: nothing is taken back until their list is there")
    func otherOwner() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        // The digest says `off`, the person's switch is still on.
        life.owner = nil
        await life.look(at: "2026-12-29 10:00")
        #expect(life.planned == all && life.macOS.standing.count == 1)
        // They turn it on for themselves, and their first answer is "none".
        let waiting = World.account(SavedResetsStatus(state: .waiting, owner: "owner-b"), name: "Client work")
        for _ in 0..<2 { await life.bench.desk.look(at: [waiting], now: life.now) }
        life.owner = "owner-b"
        life.resets = []
        await life.look(at: "2026-12-29 11:00")
        #expect(life.planned.isEmpty && life.macOS.standing.isEmpty)
    }

    @Test("taken back while nobody can say what there is: handed over again from memory", arguments: ["off", "no field"])
    func silentAndBack(how: String) async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        if how == "off" { life.owner = nil } else { life.hasField = false }
        await life.look(at: "2026-12-29 10:00")
        await life.bench.desk.setOn(false, now: life.now)
        #expect(life.planned.isEmpty)
        await life.bench.desk.setOn(true, now: life.now)
        #expect(life.planned == all && life.titles.count == 1)
        // And what a restart swallows meanwhile is made up for.
        life.macOS.held = life.macOS.held.filter { !$0.key.hasSuffix("|72h") }
        life.bench.restart(at: World.at("2027-01-07 18:00"))
        await life.look(at: "2027-01-07 18:00")
        #expect(life.titles == ["Weekly reset available", "Weekly reset ends soon"])
        #expect(life.macOS.shown.last?.body.contains("Last checked on") == true)
        // Over, it is over without an answer too.
        await life.look(at: "2027-01-10 15:00")
        #expect(life.planned.isEmpty && life.macOS.standing.isEmpty)
    }

    @Test("used while its reminders were being handed over: none is left behind")
    func goneMeanwhile() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        life.macOS.whileScheduling = { [life] in
            life.macOS.whileScheduling = nil
            life.resets = []
            await life.lookLate()
        }
        await life.look()
        for _ in 0..<2 { await life.look(at: "2026-12-28 11:00") }
        #expect(life.planned.isEmpty && life.macOS.standing.isEmpty)
    }

    @Test("a hidden account is withdrawn but not told again", arguments: ["hidden", "alerts off", "refused"])
    func silenced(how: String) async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        switch how {
        case "hidden": life.isShown = false
        case "alerts off": await life.bench.desk.setOn(false, now: life.now)
        default: life.macOS.answer = .refused
        }
        await life.look(at: "2026-12-29 10:00")
        #expect(life.planned.isEmpty)
        life.isShown = true
        life.macOS.answer = .allowed
        await life.bench.desk.setOn(true, now: life.now)
        await life.look()
        #expect(life.titles.count == 1 && life.planned == all)
    }

    @Test("turned off before the first digest of a new start, what waits is taken back too")
    func offEarly() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        life.bench.restart(at: life.now)
        await life.bench.desk.setOn(false, now: life.now)
        #expect(life.planned.isEmpty)
    }

    @Test("with alerts off, or nothing to remind of, macOS isn't asked what it holds")
    func leavesMacOSAlone() async {
        let off = Life([World.weekly()], isOn: false)
        defer { off.close() }
        await off.look()
        #expect(off.macOS.looks == 0 && off.macOS.read == 0 && off.titles.isEmpty)
        let none = Life([])
        defer { none.close() }
        for _ in 0..<5 { await none.look() }
        #expect(none.macOS.looks <= 1)
    }

    // MARK: - A time that has passed

    @Test("still waiting at macOS: a minute's grace, then sent once in its place")
    func overdueWaiting() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        await life.lookLate(at: "2027-01-09 14:15")
        // The three-day one never came either. The next is a minute away.
        #expect(life.titles.count == 1 && life.planned == ["Jan 9 14:15", "Jan 10 11:15"])
        await life.lookLate(at: "2027-01-09 14:17")
        #expect(life.titles.count == 2 && life.planned == ["Jan 10 11:15"])
        await life.look()
        #expect(life.titles.count == 2 && life.macOS.standing.count == 1)
    }

    @Test("never handed over, because alerts were off: only the newest is sent")
    func overdueUnplanned() async {
        let life = Life([World.weekly()], isOn: false)
        defer { life.close() }
        await life.look()
        await life.look(at: "2027-01-09 15:00")
        await life.bench.desk.setOn(true, now: life.now)
        await life.look()
        // The telling itself was still owed.
        #expect(life.titles == ["Weekly reset available"])
        #expect(life.planned == ["Jan 10 11:15"])
    }

    @Test("swallowed while the app was closed: sent once more")
    func swallowed() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        life.macOS.held = life.macOS.held.filter { !$0.key.hasSuffix("|72h") }
        life.bench.restart(at: World.at("2027-01-07 18:00"))
        for _ in 0..<3 { await life.look(at: "2027-01-07 18:00") }
        #expect(life.titles == ["Weekly reset available", "Weekly reset ends soon"])
    }

    @Test("swallowed while the Mac slept, with the app open: sent once more")
    func swallowedAsleep() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        await life.look(at: "2027-01-07 10:00")
        life.macOS.held = life.macOS.held.filter { !$0.key.hasSuffix("|72h") }
        life.macOS.asleep = 6 * 3600
        for _ in 0..<3 { await life.look(at: "2027-01-07 18:00") }
        #expect(life.titles == ["Weekly reset available", "Weekly reset ends soon"])
    }

    @Test("started with a clock years behind: a swallowed one is still sent")
    func wrongClock() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        life.macOS.held = life.macOS.held.filter { !$0.key.hasSuffix("|72h") }
        // Set right after the start, before the first look.
        life.bench.restart(at: World.at("2001-01-01 00:00"))
        life.macOS.asleep = World.at("2027-01-07 18:00").timeIntervalSince(World.at("2001-01-01 00:00"))
        for _ in 0..<2 { await life.look(at: "2027-01-07 18:00") }
        #expect(life.titles == ["Weekly reset available", "Weekly reset ends soon"])
    }

    @Test("it came with the app open and was cleared away: nothing")
    func cleared() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        life.macOS.run(to: World.at("2027-01-07 14:16"))
        life.macOS.standing = []
        await life.look(at: "2027-01-07 14:18")
        life.bench.restart(at: World.at("2027-01-07 15:00"))
        await life.look(at: "2027-01-07 15:00")
        #expect(life.titles.count == 2 && life.macOS.standing.isEmpty)
    }

    @Test("overdue, and the digest has nothing to say: macOS's own copy is sent")
    func overdueSilent() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        life.hasField = false
        await life.lookLate(at: "2027-01-09 15:00")
        #expect(life.titles == ["Weekly reset available", "Weekly reset ends soon"])
        #expect(life.planned == ["Jan 10 11:15"])
    }

    // MARK: - Held back

    @Test("held back: reminded but not called available, until it is")
    func heldBack() async {
        let life = Life([World.heldBack])
        defer { life.close() }
        await life.look()
        #expect(life.titles.isEmpty && life.planned == all)
        life.resets = [World.weekly()]
        await life.look(at: "2027-01-05 10:00")
        // A pause after one was used, and back: no news.
        life.resets = [World.heldBack]
        await life.look(at: "2027-01-05 11:00")
        #expect(life.macOS.standing.isEmpty)
        life.resets = [World.weekly()]
        await life.look(at: "2027-01-05 12:00")
        #expect(life.titles == ["Weekly reset available"])
    }

    @Test("not started: the early reminder says so, the last one doesn't")
    func notStarted() async {
        let life = Life([World.weekly(startsAt: World.at("2027-01-09 18:00"))])
        defer { life.close() }
        await life.look()
        let bodies = life.macOS.held.values.sorted { $0.at < $1.at }.map(\.alert.body)
        #expect(bodies.first?.hasSuffix("It can't be used before Saturday, Jan 9 at 18:00.") == true)
        #expect(bodies.last?.contains("can't be used") == false)
        await life.look(at: "2027-01-09 18:05")
        #expect(life.titles.last == "Weekly reset available")
    }

    @Test("usable and held back under one name: only the usable ones are spoken of")
    func mixed() async {
        let life = Life([World.weekly(2), World.weekly(1, .notNow)])
        defer { life.close() }
        await life.look()
        #expect(life.titles == ["2 weekly resets available"])
        #expect(Set(life.macOS.held.values.map(\.alert.title)) == ["2 weekly resets end soon"])
    }

    @Test("the second of two is told when its turn comes, though the first was told and used")
    func secondOfTwo() async {
        let starts = World.at("2027-01-05 10:00")
        for end in [World.weeklyEnd, nil] {
            let life = Life([World.weekly(end: end), World.weekly(end: end, startsAt: starts)])
            defer { life.close() }
            await life.look()
            #expect(life.titles == ["Weekly reset available"])
            life.resets = [World.weekly(end: end, startsAt: starts)]
            await life.look(at: "2026-12-30 10:00")
            #expect(life.titles.count == 1)
            for _ in 0..<2 { await life.look(at: "2027-01-05 10:05") }
            #expect(life.titles == ["Weekly reset available", "Weekly reset available"])
        }
    }

    // MARK: - Beside an announcement

    private func announcement(isQuiet: Bool, isAsking: Bool = false) -> Announcement {
        Announcement(
            key: "gift", startsAt: World.at("2026-12-28 09:00"),
            words: VendorWords(headline: "A thank-you", text: "You get a limit reset.", source: "s"),
            isQuiet: isQuiet, isAsking: isAsking)
    }

    @Test("announced loudly first: exactly one new reset takes its place without a banner")
    func lateAnswer() async {
        let life = Life([])
        defer { life.close() }
        life.hasField = false
        life.announced = [announcement(isQuiet: false)]
        await life.look()
        #expect(life.titles == ["Claude announced a reset"])
        life.hasField = true
        life.resets = [World.weekly()]
        life.announced = [announcement(isQuiet: true)]
        await life.look(at: "2026-12-28 13:00")
        #expect(life.titles.count == 1 && life.macOS.restored.count == 1)
        #expect(life.macOS.standing == Set(life.macOS.restored) && life.planned == all)
        // Answered: whatever comes after that has a banner again.
        life.resets.append(World.fable())
        await life.look(at: "2026-12-29 13:00")
        #expect(life.titles == ["Claude announced a reset", "Fable reset available"])
    }

    @Test("several new ones after a loud announcement: each has a banner")
    func lateAnswerSeveral() async {
        let life = Life([])
        defer { life.close() }
        life.hasField = false
        life.announced = [announcement(isQuiet: false)]
        await life.look()
        life.hasField = true
        life.resets = [World.weekly(), World.fable()]
        await life.look(at: "2026-12-28 13:00")
        #expect(life.titles.count == 3 && life.macOS.restored.isEmpty)
    }

    @Test("a quieted announcement stays without a banner after the switch is turned off")
    func quietedForGood() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        life.announced = [announcement(isQuiet: true)]
        await life.look()
        life.resets = []
        await life.look(at: "2026-12-29 10:00")
        life.isSwitchOn = false
        life.announced = [announcement(isQuiet: false)]
        await life.look(at: "2026-12-29 11:00")
        #expect(life.titles == ["Weekly reset available"])
    }

    @Test("the switch goes off before the list has answered: the announcement is told")
    func askedInVain() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        life.announced = [announcement(isQuiet: true, isAsking: true)]
        await life.look(at: "2026-12-28 11:00")
        life.isSwitchOn = false
        // The app knows of the switch first, the digest a moment later.
        await life.look(at: "2026-12-28 11:01")
        #expect(life.titles == ["Weekly reset available"])
        life.announced = [announcement(isQuiet: false)]
        await life.look(at: "2026-12-28 11:02")
        #expect(life.titles == ["Weekly reset available", "Claude announced a reset"])
    }

    // MARK: - Files and macOS

    @Test("the file from before saved resets is read, and nothing in it told again")
    func oldFile() async throws {
        let life = Life([])
        defer { life.close() }
        try FileManager.default.createDirectory(at: life.bench.folder, withIntermediateDirectories: true)
        let toldAt = World.at("2026-12-28 09:30").timeIntervalSinceReferenceDate
        try Data(#"{"announcements":[{"account":"default","isTakenBack":false,"key":"gift","toldAt":\#(toldAt)}]}"#.utf8)
            .write(to: life.bench.file)
        life.bench.restart(at: life.now)
        life.announced = [announcement(isQuiet: false)]
        await life.look()
        #expect(life.titles.isEmpty)
    }

    @Test("a broken file: told again rather than lost, and the reminders stay")
    func brokenFile() async throws {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        try Data("{".utf8).write(to: life.bench.file)
        life.bench.restart(at: life.now)
        await life.look()
        #expect(life.titles.count == 2 && life.planned == all)
        // Off, nothing comes, whatever the file knew.
        try Data("{".utf8).write(to: life.bench.file)
        life.bench.restart(at: life.now)
        await life.look()
        await life.bench.desk.setOn(false, now: life.now)
        #expect(life.planned.isEmpty)
    }

    @Test("a broken file, and nobody can say what there is: what macOS holds stays")
    func brokenAndSilent() async throws {
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        try Data("{".utf8).write(to: life.bench.file)
        life.bench.restart(at: life.now)
        life.hasField = false
        await life.look()
        #expect(life.planned == all && life.macOS.standing.count == 1)
    }

    @Test("macOS takes nothing: nothing counts as told, and the next look tries again")
    func failing() async {
        let life = Life([World.weekly()])
        defer { life.close() }
        life.macOS.fails = true
        await life.look()
        #expect(life.titles.isEmpty && life.planned.isEmpty)
        life.macOS.fails = false
        await life.look()
        #expect(life.titles.count == 1 && life.planned == all)
    }

    @Test("a pictured desk hands nothing over, and only the switch asks macOS")
    func pictured() async {
        await AlertDesk(pictured: true, permission: .allowed).look(at: [World.account(nil)])
        let life = Life([World.weekly()])
        defer { life.close() }
        await life.look()
        await life.look(at: "2027-01-09 15:00")
        #expect(life.macOS.asked == 0)
    }

    @Test("two accounts, two kinds, one end: each has its own")
    func several() async {
        let bench = ResetAlertTests.Bench()
        defer { bench.close() }
        let now = World.at("2026-12-28 10:00")
        let resets = [World.weekly(), World.fable(end: World.weeklyEnd)]
        await bench.desk.look(
            at: ["default", "ab12cd34"].map {
                World.account(World.status(resets, checkedAt: now, owner: $0, now: now), key: $0)
            }, now: now)
        #expect(Set(bench.macOS.shown.map(\.id)).count == 4 && bench.macOS.held.count == 12)
    }
}
