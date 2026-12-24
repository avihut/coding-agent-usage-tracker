import Foundation
import Testing

@testable import UsageCore

/// Minutes kept of deleted transcripts leave the disk on time although
/// nobody uses the account: nothing is written, so nothing else asks for a
/// scan (docs/MEASUREMENT.md "Kept history").
@Suite("Kept history: quiet accounts", .serialized)
@MainActor
struct QuietAccountExpiryTests {
    private static let tomorrow = Date().addingTimeInterval(86400)

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    // MARK: The decision

    @Test("a scan is owed once per UTC day, and never ahead of the launch scan")
    func newDay() throws {
        let evening = try #require(FlexibleISO8601.date(from: "2026-08-20T23:50:00.000Z"))
        var throttle = ActivityScanThrottle()
        #expect(!throttle.isNewDay(at: evening))
        #expect(throttle.request(at: evening) == .scan)
        #expect(throttle.finish(at: evening.addingTimeInterval(5)) == .nothing)
        #expect(!throttle.isNewDay(at: evening.addingTimeInterval(540)))
        let morning = evening.addingTimeInterval(660)
        #expect(throttle.isNewDay(at: morning))
        #expect(throttle.request(at: morning) == .scan)
        #expect(!throttle.isNewDay(at: morning.addingTimeInterval(23 * 3600)))
        #expect(throttle.isNewDay(at: morning.addingTimeInterval(24 * 3600)))
    }

    @Test("with ticks alone, a minute counts at 55 days, is gone at 57, and costs one scan a day")
    func ticksAlone() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        let call = try #require(FlexibleISO8601.date(from: "2026-08-02T01:30:00.000Z"))
        let line = """
            {"type":"assistant","timestamp":"2026-08-02T01:30:00.000Z","requestId":"r","message":{"id":"m","model":"claude-opus-5","usage":{"input_tokens":7,"output_tokens":1}}}
            """
        try fixture.write("p/a.jsonl", [line])
        let scanner = KeptTranscriptTests.scanner(fixture)
        let start = call.addingTimeInterval(30 * 86400 - 1800)
        let before = scanner.scan(now: start)
        try fixture.delete("p/a.jsonl")

        var throttle = ActivityScanThrottle()
        #expect(throttle.request(at: start) == .scan)
        var last = scanner.scan(now: start)
        _ = throttle.finish(at: start)
        var scans = 0
        for hour in 1...(27 * 24) {
            let now = start.addingTimeInterval(Double(hour) * 3600)
            if throttle.isNewDay(at: now), throttle.request(at: now) == .scan {
                last = scanner.scan(now: now)
                _ = throttle.finish(at: now)
                scans += 1
            }
            if now <= call.addingTimeInterval(55 * 86400) {
                #expect(last.timeline == before.timeline)
            }
        }
        #expect(scans == 27)
        #expect(last.timeline.isEmpty)
        #expect(last.daily == before.daily)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.minutesURL.path))
    }

    // MARK: The engines' own tick

    enum Standing: CaseIterable { case unfocused, signInExpired, planRefused, backingOff }

    @Test("an engine's tick starts the day's scan whatever its account's standing", arguments: Standing.allCases)
    func engineTick(standing: Standing) async throws {
        let fixture = try MeteringHostTests.Fixture()
        defer { fixture.tearDown() }
        try fixture.transcript(fixture.standard, id: "busy", minutesAgo: 5)
        fixture.enroll(fixture.personal)
        let token = try #require(fixture.tokens[fixture.personalID])
        switch standing {
        case .unfocused: break
        case .signInExpired: StubURLProtocol.register(token: token) { _ in (401, Data()) }
        case .planRefused:
            StubURLProtocol.register(token: token) { _ in (403, loadFixture("real-2026-12-03-plan-refused")) }
        case .backingOff: StubURLProtocol.register(token: token) { _ in (429, Data()) }
        }
        let host = fixture.makeHost()
        host.start()
        defer { host.shutdown() }
        let engine = try #require(host.engines[fixture.personalID])
        #expect(await eventually {
            engine.sessionsIndexed && !engine.isRefreshing && engine.nextRefreshAt != nil
        })
        #expect(host.focusedProfileID == "default")
        switch standing {
        case .unfocused: #expect(engine.state.error == nil)
        case .signInExpired: #expect(engine.state.error == .signInExpired)
        case .planRefused: #expect(engine.state.error == .paymentLapsed)
        case .backingOff:
            guard case .rateLimited = engine.state.error else {
                Issue.record("not backing off: \(String(describing: engine.state.error))")
                return
            }
        }
        // Inside the minute, so the write alone is not scanned before the
        // test ends: what finds the transcript is the tick.
        try fixture.transcript(fixture.personal, id: "found", minutesAgo: 5)
        engine.refresh(.timer, now: Self.tomorrow)
        #expect(await eventually { engine.sessions.map(\.id) == ["found"] })
    }

    @Test("so does a local provider's, which polls no network")
    func localTick() async throws {
        let fixture = try MultiHarnessHostTests.Fixture()
        defer { fixture.tearDown() }
        try fixture.codexRollout(daysAgo: 0.1)
        let host = fixture.makeHost([fixture.claude, fixture.codex])
        host.start()
        defer { host.shutdown() }
        let engine = try #require(host.engines["codex"])
        #expect(engine.isLocalProvider)
        #expect(await eventually {
            engine.sessionsIndexed && !engine.isRefreshing && engine.nextRefreshAt != nil
        })
        let sessions = engine.sessions.count
        try TempTree(root: fixture.codexSessions).write(
            "2026/10/14/rollout-found.jsonl", KeptRolloutTests.lines(2).joined(separator: "\n") + "\n")
        engine.refresh(.timer, now: Self.tomorrow)
        #expect(await eventually { engine.sessions.count == sessions + 1 })
    }

    // MARK: Accounts without an engine

    /// Keeps one minute that has expired by now, as a scan 57 days ago left it.
    private func plantExpiredMinute(_ store: KeptTokenHistoryStore) {
        let then = Date().addingTimeInterval(-57 * 86400)
        let minute = Date(timeIntervalSince1970: (then.timeIntervalSince1970 / 60).rounded(.down) * 60 - 300)
        let tally = TokenTally(input: 5, output: 1)
        var opened = store.open(now: then)
        opened.history.records[1] = .init(
            days: ["2026-08-01": .init(messages: 1, models: ["claude-opus-5": tally])],
            slots: [TokenSlot(t: minute, model: "claude-opus-5", tally: tally)])
        #expect(store.save(opened, cache: Data("{}".utf8), now: then))
        #expect(FileManager.default.fileExists(atPath: store.minutesURL.path))
    }

    private func store(_ fixture: MeteringHostTests.Fixture) -> KeptTokenHistoryStore {
        KeptTokenHistoryStore(directory: StorageScope.supportDirectory(
            bundleID: "com.test.host", providerID: "claude", profileID: fixture.personalID,
            roots: fixture.roots))
    }

    @Test("a dormant account's minutes expire at launch and on the reprobe, once a day")
    func dormant() async throws {
        let fixture = try MeteringHostTests.Fixture()
        defer { fixture.tearDown() }
        try fixture.write(fixture.personal, historyAge: 40 * 86400)
        fixture.enroll(fixture.personal, addedAgo: 60 * 86400)
        let store = store(fixture)
        let minutes = store.minutesURL.path
        plantExpiredMinute(store)
        let days = try Data(contentsOf: store.daysURL)

        let host = fixture.makeHost()
        host.start()
        defer { host.shutdown() }
        #expect(host.dormant == [fixture.personalID])
        #expect(host.engines[fixture.personalID] == nil)
        #expect(await eventually { !FileManager.default.fileExists(atPath: minutes) })
        #expect(try Data(contentsOf: store.daysURL) == days)

        // The day's turn is taken; the next day's comes with a reprobe.
        #expect(host.dormantExpiryDay != nil)
        plantExpiredMinute(store)
        host.dormantExpiryDay = nil
        host.reprobe()
        #expect(await eventually { !FileManager.default.fileExists(atPath: minutes) })
        #expect(host.dormantExpiryDay != nil)
        #expect(host.dormant == [fixture.personalID])
    }

    @Test("an account turned off is not metered, and left as it is")
    func turnedOff() throws {
        let fixture = try MeteringHostTests.Fixture()
        defer { fixture.tearDown() }
        try fixture.write(fixture.personal, historyAge: 40 * 86400)
        fixture.enroll(fixture.personal, addedAgo: 60 * 86400, enabled: false)
        let host = fixture.makeHost()
        host.start()
        defer { host.shutdown() }
        #expect(host.dormantHistories.isEmpty)
    }

    @Test("minutes that can't be read expire too")
    func unusableMinutes() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try Data("not json".utf8).write(to: fixture.store.minutesURL)
        fixture.store.expire(now: Date())
        #expect(!FileManager.default.fileExists(atPath: fixture.store.minutesURL.path))
    }
}
