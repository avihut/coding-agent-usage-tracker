import Foundation
import Testing

@testable import UsageCore

/// What the pictures may show of the learned week. Everybody here is invented.
@Suite("Typical week: a guess is never drawn")
struct TypicalWeekTests {
    /// Six weeks, a reading at both ends of every 4-hour block, each block in
    /// a window of its own. `days` and `blocks` multiply to the points gained;
    /// `full` was only ever seen at 100%, `off` never watched.
    static func learned(
        days: [Int] = [1, 6, 5, 6, 4, 5, 2], blocks: [Int] = [0, 0, 2, 3, 2, 1],
        fullDays: Set<Int> = [], fullBlocks: Set<Int> = [], off: Set<Int> = []
    ) throws -> WeeklyProfile {
        try #require(WeeklyProfile.build(
            samples: samples(days: days, blocks: blocks, fullDays: fullDays, fullBlocks: fullBlocks, off: off),
            label: "W", calendar: WeeklyProfileTests.gmt))
    }

    static func samples(
        days: [Int], blocks: [Int], fullDays: Set<Int>, fullBlocks: Set<Int>, off: Set<Int>
    ) -> [UsageSample] {
        (0..<42 * WeeklyProfile.blocksPerDay).flatMap { index -> [UsageSample] in
            let block = index % WeeklyProfile.blocksPerDay
            // `at(0, _)` is a Monday.
            let day = (index / WeeklyProfile.blocksPerDay + 1) % 7
            guard !off.contains(day) else { return [] }
            let start = WeeklyProfileTests.at(index / WeeklyProfile.blocksPerDay, Double(block) * 4)
            let isFull = fullDays.contains(day) || fullBlocks.contains(block)
            return [(0.0, isFull ? 100 : 0), (4 * 3600 - 1, isFull ? 100 : days[day] * blocks[block])].map {
                WeeklyProfileTests.sample(start.addingTimeInterval($0.0), $0.1, reset: start.addingTimeInterval(7 * 86400))
            }
        }
    }

    /// A shown week, Saturday to Friday.
    static let bars: [(weekday: Int, value: Double)] = [(6, 9), (0, 4), (1, 31), (2, 22), (3, 27), (4, 18), (5, 7)]

    // MARK: - Without a guess

    /// Written down from the code before this rule existed.
    @Test("a week without a guess is drawn exactly as before")
    func unchanged() throws {
        let profile = try Self.learned(), line = try #require(profile.typicalLine(over: Self.bars))
        let heights = [
            8.137931034482758, 4.068965517241379, 24.413793103448274, 20.344827586206893,
            24.413793103448274, 16.275862068965516, 20.344827586206893,
        ]
        #expect(zip(line, heights).allSatisfy { abs(($0 ?? -1) - $1) < 1e-12 }, "\(line)")
        // Sunday, Monday and Saturday of the rhythm.
        let squares = [
            0: [0, 0, 0.11111111111111112, 0.16666666666666666, 0.11111111111111112, 0.05555555555555556],
            1: [0, 0, 0.6666666666666667, 1, 0.6666666666666667, 0.33333333333333337],
            6: [0, 0, 0.22222222222222224, 0.3333333333333333, 0.22222222222222224, 0.11111111111111112],
        ]
        for (day, strengths) in squares {
            for (block, strength) in strengths.enumerated() {
                #expect(abs(try #require(profile.squareStrength(day * 6 + block)) - strength) < 1e-12)
            }
        }
        #expect(UsageFormatting.typicalWeekCaption(profile) == "– – typical week · learned from your usage history")
    }

    @Test("a Mac that is off on some days, or all but one, draws as before")
    func offIsNoGuess() throws {
        for off: Set<Int> in [[0, 6], [0, 2, 3, 4, 5, 6]] {
            let profile = try Self.learned(off: off), line = try #require(profile.typicalLine(over: Self.bars))
            let total = Self.bars.reduce(0) { $0 + $1.value }
            #expect(!profile.isGuessed)
            for (height, bar) in zip(line, Self.bars) {
                #expect(abs(try #require(height) - profile.weekdayShares()[bar.weekday] * total) < 1e-12)
            }
        }
    }

    // MARK: - With one

    @Test("guessed days have no height, and the others share out their own bars", arguments: [
        [0, 6], [0, 3, 4, 5, 6], [2, 4],
    ] as [Set<Int>])
    func guessedDays(days: Set<Int>) throws {
        let profile = try Self.learned(fullDays: days), line = try #require(profile.typicalLine(over: Self.bars))
        #expect(profile.guessedDays == days)
        for (height, bar) in zip(line, Self.bars) { #expect((height == nil) == days.contains(bar.weekday)) }
        let own = Self.bars.filter { !days.contains($0.weekday) }.reduce(0) { $0 + $1.value }
        #expect(abs(line.compactMap { $0 }.reduce(0, +) - own) < 1e-9)
        // Monday against Friday or Tuesday, in the proportion they were seen in.
        let height = Dictionary(uniqueKeysWithValues: zip(Self.bars.map(\.weekday), line))
        if let friday = height[5] ?? nil { #expect(abs((height[1]! ?? 0) / friday - 6.0 / 5) < 1e-9) }
        if let tuesday = height[2] ?? nil { #expect(abs((height[1]! ?? 0) / tuesday - 6.0 / 5) < 1e-9) }
        #expect(UsageFormatting.typicalWeekCaption(profile)
            == "– – typical week · leaves out days your limit was always full")
    }

    @Test("work done on a guessed day lifts nothing")
    func workOnAGuessedDay() throws {
        let profile = try Self.learned(fullDays: [0, 6])
        let busy = Self.bars.map { $0.weekday == 6 ? (weekday: 6, value: 500.0) : $0 }
        #expect(profile.typicalLine(over: busy) == profile.typicalLine(over: Self.bars))
        // And alone it gives the line nothing to stand on.
        #expect(profile.typicalLine(over: Self.bars.map { ($0.weekday, $0.weekday == 6 ? 500 : 0) }) == nil)
    }

    @Test("a guessed time of day stays out of every day's share")
    func guessedBlock() throws {
        var profile = try Self.learned(fullBlocks: [5])
        #expect(profile.guessedBlocks == [5] && profile.guessedDays.isEmpty)
        #expect(UsageFormatting.typicalWeekCaption(profile)
            == "– – typical week · leaves out hours your limit was always full")
        let line = try #require(profile.typicalLine(over: Self.bars))
        // Whatever the guess says, the line doesn't hear it.
        var rates = profile.rates
        rates[1 * 6 + 5] = 50
        profile = WeeklyProfile(
            rates: rates, observedHours: profile.observedHours, globalRatePerHour: profile.globalRatePerHour,
            historySpan: profile.historySpan, pairCount: profile.pairCount, guessedBlocks: [5], calendar: WeeklyProfileTests.gmt)
        #expect(profile.typicalLine(over: Self.bars) == line)
    }

    @Test("a guessed day and a guessed time together: both left out, the days named")
    func both() throws {
        let profile = try Self.learned(fullDays: [6], fullBlocks: [5])
        let line = try #require(profile.typicalLine(over: Self.bars))
        #expect(line[0] == nil && line.dropFirst().allSatisfy { $0 != nil })
        #expect(profile.squareStrength(6 * 6 + 3) == nil && profile.squareStrength(1 * 6 + 5) == nil)
        #expect(UsageFormatting.typicalWeekCaption(profile)
            == "– – typical week · leaves out days your limit was always full")
    }

    @Test("one day seen is no line, and the words are true whether the others were full or the Mac was off")
    func oneDaySeen() throws {
        let full = try Self.learned(fullDays: [0, 2, 3, 4, 5, 6])
        #expect(full.typicalLine(over: Self.bars) == nil)
        #expect(UsageFormatting.typicalWeekCaption(full) == "No typical week yet · your limit was full on all days but one")
        let off = try Self.learned(fullDays: [2, 3, 4, 5], off: [0, 6])
        #expect(off.guessedDays == [2, 3, 4, 5] && off.typicalLine(over: Self.bars) == nil)
        #expect(UsageFormatting.typicalWeekCaption(off) == "No typical week yet · too few days below your limit")
    }

    @Test("no day seen below 100% counts down to nothing")
    func neverSeenBelow() throws {
        let days = Set(0..<7), full = Self.samples(days: [], blocks: [], fullDays: days, fullBlocks: [], off: [])
        #expect(WeeklyProfile.build(samples: full, label: "W", calendar: WeeklyProfileTests.gmt) == nil)
        #expect(WeeklyProfile.onlyEverFull(samples: full, label: "W"))
        #expect(UsageFormatting.typicalWeekCaption(nil, onlyEverFull: true)
            == "No typical week yet · too few days below your limit")
        // Two weeks first; one reading below 100 ends it; another limit's don't count.
        #expect(!WeeklyProfile.onlyEverFull(samples: Array(full.prefix(13 * 12)), label: "W"))
        #expect(!WeeklyProfile.onlyEverFull(samples: full + [WeeklyProfileTests.sample(WeeklyProfileTests.at(42, 0), 99)], label: "W"))
        #expect(!WeeklyProfile.onlyEverFull(samples: full, label: nil))
        #expect(!WeeklyProfile.onlyEverFull(samples: full, label: "Other") && !WeeklyProfile.onlyEverFull(samples: [], label: "W"))
        #expect(UsageFormatting.typicalWeekCaption(nil) == UsageFormatting.forecastActivation(remaining: 14 * 86400))
    }

    @Test("the digest says it too, for the terminal app: a sentence in the countdown's place, nothing else")
    func digestSaysWhy() throws {
        let days = Set(0..<7), full = Self.samples(days: [], blocks: [], fullDays: days, fullBlocks: [], off: [])
        let forever = try #require(Self.digest(meters: true, samples: full).engine.forecastProfile)
        #expect(forever.caption == "No typical week yet · too few days below your limit")
        let countdown = "Personalized forecast activates in 14 days — learning your weekly rhythm."
        // Full for less than two weeks; and the first launch, before any limit
        // is known, whatever the history holds.
        for digest in [
            try Self.digest(meters: true, samples: Array(full.prefix(13 * 12))),
            try Self.digest(meters: true, samples: []), try Self.digest(meters: false, samples: full),
        ] {
            let early = try #require(digest.engine.forecastProfile)
            #expect(early.caption == countdown)
            #expect(early == ForecastProfile(
                isReady: forever.isReady, historySpanSeconds: forever.historySpanSeconds,
                remainingSeconds: forever.remainingSeconds, caption: countdown))
        }
    }

    /// One account's digest: a weekly limit at 100%, or no reading yet.
    private static func digest(meters: Bool, samples: [UsageSample]) throws -> LiveState {
        let now = WeeklyProfileTests.at(42, 0)
        return LiveStateBuilder.build(
            provider: ClaudeProvider(), host: "app", pid: 1, appVersion: "0",
            state: meters ? .live(Snapshot(
                meters: [Meter(id: "w", label: "W", percent: 100, resetsAt: nil, level: .critical, rank: 1)],
                fetchedAt: now)) : .loading,
            predictions: [:], samples: samples, timeline: [], activity: [],
            pricing: PricingTable(rates: [:], fetchedAt: now, source: .live),
            colorLedger: ModelColorLedger(hues: [:], shades: [:]), graceSeconds: 0, activeInterval: 300,
            paceMultiplier: 1, nextPollAt: nil, backoffUntil: nil, apiBudget: nil,
            now: now, calendar: WeeklyProfileTests.gmt, locale: Locale(identifier: "en_US_POSIX"))
    }

    @Test("the squares' scale comes from the hours seen")
    func squares() throws {
        // The guess is the highest rate in this week.
        let profile = WeeklyProfile(
            rates: (0..<42).map { $0 < 6 ? 9 : $0 == 10 ? 2 : 1 }, observedHours: Array(repeating: 8, count: 42),
            globalRatePerHour: 1, historySpan: 28 * 86400, pairCount: 100, guessedDays: [0], calendar: WeeklyProfileTests.gmt)
        #expect((0..<6).allSatisfy { profile.squareStrength($0) == nil })
        #expect(profile.squareStrength(10) == 1 && profile.squareStrength(11) == 0.5)
        #expect(UsageFormatting.guessedSquare == "Unknown · your limit was always full then")
    }
}
