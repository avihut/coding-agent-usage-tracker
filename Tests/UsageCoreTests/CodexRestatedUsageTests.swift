import Foundation
import Testing
@testable import UsageCore

/// Codex sometimes writes a `token_count` event again without a model call
/// behind it: same last usage, and — the proof — the same running total. Cases
/// that go through `counted` read a rollout through BOTH counting paths, the
/// scan and the session detail, which must agree.
@Suite("Codex restated usage")
struct CodexRestatedUsageTests {
    private static let last = usage(100, cached: 40, output: 20)

    private static func usage(_ input: Int, cached: Int = 0, output: Int) -> String {
        #"{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output)}"#
    }

    /// The running total after `calls` calls of `last`.
    private static func total(_ calls: Int) -> String {
        usage(100 * calls, cached: 40 * calls, output: 20 * calls)
    }

    /// One event; `total` nil leaves the field out.
    private static func event(
        _ second: Int, last: String = last, total: String?, limits: String = ""
    ) -> String {
        let totalField = total.map { #","total_token_usage":\#($0)"# } ?? ""
        let stamp = String(format: "2026-08-15T10:%02d:%02d.000Z", second / 60, second % 60)
        return #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","#
            + #""info":{"last_token_usage":\#(last)\#(totalField)}\#(limits)}}"#
    }

    private struct Counted: Equatable {
        let calls: Int
        let tokens: Int
        init(_ calls: Int, _ tokens: Int) {
            self.calls = calls
            self.tokens = tokens
        }
    }

    /// Calls and tokens as the scan counts them, after checking that the
    /// session detail lists the same.
    private func counted(_ lines: [String]) throws -> Counted {
        let fixture = try CodexFixture()
        defer { fixture.tearDown() }
        try fixture.writeRollout("2026/08/15/rollout-a.jsonl", lines: lines)
        let source = CodexActivitySource(root: fixture.root, cacheDirectory: fixture.cacheDirectory)
        let day = try #require(source.scanTranscripts(now: Date()).daily.first)
        let rows = try #require(source.sessionDetail(id: "rollout-a")).rows
        let tallies = rows.compactMap { row -> TokenTally? in
            if case .apiCall(_, let tally, _) = row.kind { tally } else { nil }
        }
        #expect(tallies.count == day.messages)
        #expect(tallies.reduce(0) { $0 + $1.total } == day.tokens)
        return Counted(day.messages, day.tokens)
    }

    @Test("an event that repeats the usage and the running total is one call")
    func restatement() throws {
        let result = try counted([
            Self.event(0, total: Self.total(1)),
            Self.event(13, total: Self.total(1)),
            Self.event(100, total: Self.total(1)),
            Self.event(200, total: Self.total(2)),
        ])
        #expect(result == Counted(2, 240))
    }

    @Test("equal calls in a row are distinct when the running total moves")
    func equalCalls() throws {
        let result = try counted((1 ... 3).map { Self.event($0, total: Self.total($0)) })
        #expect(result == Counted(3, 360))
    }

    @Test("a different usage under an unchanged total still counts")
    func sameTotalOtherUsage() throws {
        let result = try counted([
            Self.event(0, total: Self.total(2)),
            Self.event(1, last: Self.usage(50, output: 10), total: Self.total(2)),
        ])
        #expect(result == Counted(2, 180))
    }

    /// A total this build can't read proves nothing, and must not take the
    /// event's own usage down with it.
    @Test("an unreadable running total never hides a call", arguments: [
        nil, "null", "{}", "5", #""x""#, "[]", "true",
        #"{"input_tokens":100}"#, #"{"output_tokens":20}"#,
        #"{"input_tokens":1.5,"output_tokens":20}"#,
        #"{"input_tokens":1e400,"output_tokens":20}"#,
        #"{"input_tokens":"100","output_tokens":20}"#,
        #"{"input_tokens":100,"cached_input_tokens":"40","output_tokens":20}"#,
    ])
    func unreadableTotal(_ total: String?) throws {
        let result = try counted([Self.event(0, total: total), Self.event(1, total: total)])
        #expect(result == Counted(2, 240))
    }

    @Test("an unreadable total breaks the chain: the next event counts")
    func brokenChain() throws {
        let result = try counted([
            Self.event(0, total: Self.total(1)),
            Self.event(1, total: nil),
            Self.event(2, total: Self.total(1)),
        ])
        #expect(result == Counted(3, 360))
    }

    /// A total smaller than the call it should contain isn't a running total.
    @Test("a total that never moves proves nothing", arguments: [
        usage(0, output: 0), usage(99, output: 20), usage(100, output: 19),
    ])
    func impossibleTotal(_ total: String) throws {
        let result = try counted([Self.event(0, total: total), Self.event(1, total: total)])
        #expect(result == Counted(2, 240))
    }

    @Test("an event without usage in between doesn't hide a restatement")
    func emptyUsageBetween() throws {
        let result = try counted([
            Self.event(0, total: Self.total(1)),
            Self.event(1, last: Self.usage(0, output: 0), total: Self.total(1)),
            Self.event(2, total: Self.total(1)),
        ])
        #expect(result == Counted(1, 120))
    }

    @Test("an event without usage that moves the total ends the comparison")
    func emptyUsageMovesTheTotal() throws {
        let result = try counted([
            Self.event(0, total: Self.total(1)),
            Self.event(1, last: Self.usage(0, output: 0), total: Self.total(2)),
            Self.event(2, total: Self.total(1)),
        ])
        #expect(result == Counted(2, 240))
    }

    @Test("a restatement neither extends the session nor counts as active time")
    func sessionSpan() throws {
        let fixture = try CodexFixture()
        defer { fixture.tearDown() }
        try fixture.writeRollout("2026/08/15/rollout-a.jsonl", lines: [
            Self.event(0, total: Self.total(1)),
            Self.event(50 * 60, total: Self.total(1)),
        ])
        let source = CodexActivitySource(root: fixture.root, cacheDirectory: fixture.cacheDirectory)
        let session = try #require(source.scanTranscripts(now: Date()).sessions.first)
        #expect(session.apiCalls == 1)
        #expect(session.end == FlexibleISO8601.date(from: "2026-08-15T10:00:00.000Z"))
        #expect(session.activeSeconds == 60)
    }

    /// What a restatement is FOR is often its limits: the usage is old, the
    /// percents are new.
    @Test("a restatement's limits are still the newest reading")
    func limitsStillRead() throws {
        let fixture = try CodexFixture()
        defer { fixture.tearDown() }
        func limits(_ percent: Int) -> String {
            #","rate_limits":{"primary":{"used_percent":\#(percent),"window_minutes":300,"resets_at":1792000000}}"#
        }
        try fixture.writeRollout("2026/08/15/rollout-a.jsonl", lines: [
            Self.event(0, total: Self.total(1), limits: limits(10)),
            Self.event(60, total: Self.total(1), limits: limits(25)),
        ])
        let payload = try JSONDecoder().decode(
            CodexUsagePayload.self, from: CodexRollouts.latestUsagePayload(root: fixture.root))
        #expect(payload.primary?.usedPercent == 25)
        #expect(payload.capturedAt == FlexibleISO8601.date(from: "2026-08-15T10:01:00.000Z"))
    }

    /// Records parsed before the rule hold the overcount, and a compressed
    /// rollout never changes again — only the cache version re-reads it.
    @Test("a cache from before the rule is re-read")
    func olderCache() throws {
        let fixture = try CodexFixture()
        defer { fixture.tearDown() }
        try fixture.writeRollout("2026/08/15/rollout-a.jsonl", lines: [
            Self.event(0, total: Self.total(1)), Self.event(13, total: Self.total(1)),
        ])
        let source = CodexActivitySource(root: fixture.root, cacheDirectory: fixture.cacheDirectory)
        _ = source.scanTranscripts(now: Date())
        let url = fixture.cacheDirectory.appending(path: "activity-cache.json")
        var cache = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        cache["version"] = 2
        let files = try #require(cache["files"] as? [String: [String: Any]])
        cache["files"] = files.mapValues { record in
            var record = record
            record["days"] = (record["days"] as? [[String: Any]])?.map { day in
                day.merging(["tokens": 240, "messages": 2]) { $1 }
            }
            return record
        }
        try JSONSerialization.data(withJSONObject: cache).write(to: url)
        let day = try #require(source.scanTranscripts(now: Date()).daily.first)
        #expect(Counted(day.messages, day.tokens) == Counted(1, 120))
    }
}
