import Foundation
import Testing
@testable import UsageCore

/// The daily meter's day is Google's, not the Mac's: the count, the reset
/// shown and the window's length are one Pacific day. Every other day in the
/// app is a local one.
@Suite("Gemini's quota day")
struct GeminiQuotaDayTests {
    private static func date(_ iso: String) throws -> Date {
        try #require(FlexibleISO8601.date(from: iso))
    }

    /// The meter as read at `now`, out of a cap of ten.
    private static func meter(prompts: [Date], now: Date) throws -> Meter {
        let fixture = try GeminiFixture()
        defer { fixture.tearDown() }
        try fixture.writeLog(prompts: prompts)
        let payload = try GeminiTraces.usagePayload(root: fixture.root, cap: 10, now: now)
        let snapshot = try GeminiMeterBuilder.snapshot(fromPayload: payload, thresholds: .standard)
        return try #require(snapshot.meters.first)
    }

    /// Five prompts in the ten minutes before each zone's own midnight, all
    /// on 17 August 2026, read a second before it and a second after. The
    /// host's zone never enters.
    @Test("another zone's midnight is not a reset; Los Angeles's is", arguments: [
        ("Asia/Jerusalem", "2026-08-16T21:00:00Z", 50),
        ("UTC", "2026-08-17T00:00:00Z", 50),
        ("America/Los_Angeles", "2026-08-17T07:00:00Z", 0),
    ])
    func localMidnight(zone: String, midnight: String, after: Int) throws {
        let midnight = try Self.date(midnight)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        #expect(calendar.startOfDay(for: midnight) == midnight)
        let prompts = (1...5).map { midnight.addingTimeInterval(-120 * Double($0)) }

        let readings = try [-1.0, 1].map { offset -> UsageSample in
            let now = midnight.addingTimeInterval(offset)
            let meter = try Self.meter(prompts: prompts, now: now)
            return UsageSample(
                t: now, percents: [meter.label: try #require(meter.percent)],
                resets: [meter.label: try #require(meter.resetsAt)])
        }
        #expect(readings.flatMap(\.percents.values) == [50, after])
        // A meter that empties before its reset reads as Google giving the
        // quota back, and files a notice saying so.
        #expect(NoticeDetector.grants(
            samples: readings, since: nil, now: midnight.addingTimeInterval(2)).isEmpty)
    }

    /// One prompt just before the Pacific day and one just inside each end
    /// of it. The day in March that loses an hour and the one in November
    /// that gains it are whole days too.
    @Test("count, reset and window share one Pacific day, also when the clocks change", arguments: [
        ("2026-08-16T07:00:00Z", "2026-08-17T07:00:00Z", 24),
        ("2026-03-08T08:00:00Z", "2026-03-09T07:00:00Z", 23),
        ("2026-11-01T07:00:00Z", "2026-11-02T08:00:00Z", 25),
    ])
    func pacificDay(start: String, end: String, hours: Int) throws {
        let (start, end) = (try Self.date(start), try Self.date(end))
        let prompts = [start.addingTimeInterval(-1), start.addingTimeInterval(1), end.addingTimeInterval(-60)]

        let before = try Self.meter(prompts: prompts, now: start.addingTimeInterval(-1))
        #expect(before.resetsAt == start)

        let first = try Self.meter(prompts: Array(prompts.prefix(2)), now: start.addingTimeInterval(1))
        #expect(first.percent == 10)
        #expect(first.resetsAt == end)

        let last = try Self.meter(prompts: prompts, now: end.addingTimeInterval(-1))
        #expect(last.percent == 20)
        #expect(last.resetsAt == end)
        #expect(last.limitWindow == TimeInterval(hours * 3600))

        let after = try Self.meter(prompts: prompts, now: end)
        #expect(after.percent == 0)
        #expect(try #require(after.resetsAt) > end)
    }

    /// Ten minutes either side of midnight in Jerusalem: one Pacific day to
    /// the meter, two days to the heatmap, and one prompt for "today".
    @Test("the heatmap and today's totals stay on local days")
    func activityStaysLocal() throws {
        var jerusalem = Calendar(identifier: .gregorian)
        jerusalem.timeZone = try #require(TimeZone(identifier: "Asia/Jerusalem"))
        let midnight = try Self.date("2026-08-16T21:00:00Z")
        let now = midnight.addingTimeInterval(660)
        let prompts = [midnight.addingTimeInterval(-600), midnight.addingTimeInterval(600)]
        let fixture = try GeminiFixture()
        defer { fixture.tearDown() }
        try fixture.writeLog(prompts: prompts)

        let days = GeminiTraces.promptDays(root: fixture.root, calendar: jerusalem)
        #expect(days == [jerusalem.startOfDay(for: prompts[0]): 1, midnight: 1])
        let today = LiveStateBuilder.activity(
            ActivityMerge.merge(transcripts: [], prompts: days), timeline: [],
            pricing: GeminiProvider().bundledRates, now: now, calendar: jerusalem, rows: { _ in [] })
        #expect(today.rollup.todayPrompts == 1)
        #expect(try Self.meter(prompts: prompts, now: now).percent == 20)

        // What the app paints is that same walk, on this Mac's calendar.
        #expect(GeminiActivitySource(root: fixture.root).scanPromptDays()
            == GeminiTraces.promptDays(root: fixture.root, calendar: .current))
    }
}
