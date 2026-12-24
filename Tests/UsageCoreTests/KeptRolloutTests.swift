import Foundation
import Testing

@testable import UsageCore

/// The same promise for Codex: a rollout deleted, archived, moved or
/// compressed never moves a total.
@Suite("Kept history: Codex")
struct KeptRolloutTests {
    private static let now = Date(timeIntervalSince1970: 1_792_500_000)
    private static let path = "2026/10/14/rollout-2026-10-14T20-05-00-synthetic.jsonl"

    private func source(_ fixture: KeptFixture) -> CodexActivitySource {
        CodexActivitySource(root: fixture.root, cacheDirectory: fixture.storage, calendar: KeptFixture.utc)
    }

    private func scan(_ fixture: KeptFixture) -> TranscriptScan {
        source(fixture).scanTranscripts(now: Self.now)
    }

    private func put(_ data: Data, _ path: String, _ fixture: KeptFixture) throws {
        let url = fixture.root.appending(path: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    static func lines(_ count: Int) -> [String] {
        (1...count).flatMap { n in
            [
                #"{"timestamp":"2026-10-1\#(n % 5)T09:0\#(n):00.000Z","type":"event_msg","payload":{"type":"user_message","message":"SECRET-PROMPT"}}"#,
                #"{"timestamp":"2026-10-1\#(n % 5)T09:0\#(n):30.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\#(100 + n),"cached_input_tokens":10,"output_tokens":\#(n)}}}}"#,
            ]
        }
    }

    @Test("a deleted rollout leaves the list; its days, prompts and minutes stay")
    func deletion() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("2026/10/14/rollout-a.jsonl", Self.lines(7))
        try fixture.write("2026/10/14/rollout-b.jsonl", Self.lines(2))
        let before = scan(fixture)
        #expect(before.daily.reduce(0) { $0 + $1.prompts } == 9)
        try fixture.delete("2026/10/14/rollout-a.jsonl")
        #expect(source(fixture).scanTranscriptsReadOnly(now: Self.now).daily == before.daily)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.daysURL.path))
        let after = scan(fixture)
        #expect(Totals(after) == Totals(before))
        #expect(after.sessions.map(\.id) == ["rollout-b"])
        let stored = try fixture.stored(cache: false)
        #expect(scan(fixture) == after)
        #expect(try fixture.stored(cache: false) == stored)
        #expect(source(fixture).cachedScan(now: Self.now)?.scan == after)
        try fixture.corruptCache()
        #expect(scan(fixture) == after)
        try fixture.delete("2026/10/14/rollout-b.jsonl")
        #expect(Totals(scan(fixture)) == Totals(before))
        #expect(try !fixture.storedText().contains("SECRET"))
    }

    @Test("moved, restored whole, and restored from an older backup: once each")
    func returns() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("2026/10/14/rollout-a.jsonl", Self.lines(7))
        let before = scan(fixture)
        try fixture.move("2026/10/14/rollout-a.jsonl", to: "elsewhere/rollout-a.jsonl")
        #expect(scan(fixture) == before)
        try fixture.delete("elsewhere/rollout-a.jsonl")
        #expect(Totals(scan(fixture)) == Totals(before))
        try fixture.write("2026/10/14/rollout-a.jsonl", Self.lines(4))
        #expect(Totals(scan(fixture)) == Totals(before))
        try fixture.write("2026/10/14/rollout-a.jsonl", Self.lines(7))
        #expect(scan(fixture) == before)
        #expect(fixture.store.open(now: Self.now).history.records.isEmpty)
        try fixture.write("2026/10/14/rollout-a.jsonl", Self.lines(3))
        #expect(Totals(scan(fixture)) == Totals(before))
    }

    @Test("compressed under the same id: once, and the plain numbers stand in for bytes that don't decode")
    func compressed() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try put(ZstdFixture.data("rollout.jsonl"), Self.path, fixture)
        let before = scan(fixture)
        try fixture.delete(Self.path)
        #expect(Totals(scan(fixture)) == Totals(before))
        let whole = try ZstdFixture.data("rollout.jsonl.zst")
        try put(whole.prefix(whole.count / 2), Self.path + ".zst", fixture)
        #expect(Totals(scan(fixture)) == Totals(before))
        try put(whole, Self.path + ".zst", fixture)
        #expect(scan(fixture) == before)
        #expect(fixture.store.open(now: Self.now).history.records.isEmpty)
    }

    @Test("a root that is away is not a deletion")
    func rootAway() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("2026/10/14/rollout-a.jsonl", Self.lines(7))
        let now = Date()
        let before = source(fixture).scanTranscripts(now: now)
        let stored = try fixture.stored()
        try FileManager.default.moveItem(
            at: fixture.root, to: fixture.aside.appending(path: "agent"))
        #expect(source(fixture).scanTranscripts(now: now) == before)
        #expect(try fixture.stored() == stored)
        try FileManager.default.moveItem(
            at: fixture.aside.appending(path: "agent"), to: fixture.root)
        let folder = fixture.root.appending(path: "2026/10/14").path
        chmod(folder, 0)
        #expect(source(fixture).scanTranscripts(now: now) == before)
        chmod(folder, 0o755)
        #expect(fixture.store.open(now: now).history.records.isEmpty)
    }

    /// The installed build writes version 2. Its repeated usage is counted
    /// twice, so a live copy always replaces a record made from it.
    @Test("an upgrade keeps rollouts already gone, from either cache version", arguments: [2, 3])
    func upgrade(version: Int) throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("2026/10/14/rollout-gone.jsonl", Self.lines(5))
        try fixture.write("2026/10/14/rollout-live.jsonl", Self.lines(3))
        let before = scan(fixture)
        var cache = try #require(JSONSerialization.jsonObject(
            with: Data(contentsOf: fixture.store.cacheURL)) as? [String: Any])
        cache["version"] = version
        try JSONSerialization.data(withJSONObject: cache).write(to: fixture.store.cacheURL)
        try fixture.delete("2026/10/14/rollout-gone.jsonl")
        for _ in 0..<2 { #expect(Totals(scan(fixture)) == Totals(before)) }

        // Back with one call fewer than was recorded: only version 2's
        // figures may be wrong about that.
        try fixture.write("2026/10/14/rollout-gone.jsonl", Self.lines(4))
        let calls = scan(fixture).daily.reduce(0) { $0 + $1.messages }
        #expect(calls == (version == 2 ? 7 : 8))
    }

    @Test("a day counted in another time zone keeps its date")
    func timeZones() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        var home = KeptFixture.utc
        home.timeZone = TimeZone(secondsFromGMT: 3 * 3600)!
        var away = KeptFixture.utc
        away.timeZone = TimeZone(secondsFromGMT: -5 * 3600)!
        try fixture.write("2026/10/14/rollout-a.jsonl", Self.lines(1))
        func scan(_ calendar: Calendar) -> [DateComponents] {
            CodexActivitySource(root: fixture.root, cacheDirectory: fixture.storage, calendar: calendar)
                .scanTranscripts(now: Self.now).daily
                .map { calendar.dateComponents([.year, .month, .day], from: $0.day) }
        }
        let before = scan(home)
        try fixture.delete("2026/10/14/rollout-a.jsonl")
        #expect(scan(away) == before)
    }
}
