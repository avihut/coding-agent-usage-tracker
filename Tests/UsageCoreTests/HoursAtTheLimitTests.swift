import Foundation
import Testing

@testable import UsageCore

/// Someone who runs out every week. Hours at 100% say nothing about what they
/// would have used, so the learned week leaves them out.
/// Everybody here is invented (`OfferWorld`).
@Suite("Learned week: hours at 100% are unknown")
struct HoursAtTheLimitTests {
    private static let day = OfferWorld.day, hour = OfferWorld.hour, label = "Weekly"
    /// Points a week of `OfferWorld.rhythm` costs at a point an hour.
    private static let week = stride(from: 0, to: OfferWorld.week, by: 1800).reduce(0) {
        $0 + OfferWorld.rhythm(OfferWorld.begin.addingTimeInterval($1)) / 2
    }
    /// Would use `demand` percent in a week with no limit.
    private static func world(_ demand: Double, work: @escaping @Sendable (Date) -> Double = { _ in 1 }) -> OfferWorld {
        OfferWorld(pointsPerHour: demand / week, work: work)
    }
    private static func learned(_ samples: [UsageSample]) throws -> WeeklyProfile {
        try #require(WeeklyProfile.build(samples: samples, label: label, calendar: OfferWorld.calendar))
    }
    private static func block(_ day: Int, _ block: Int) -> Int { day * WeeklyProfile.blocksPerDay + block }

    // MARK: - What is learned

    /// Two weeks of Monday-to-Monday windows, a reading every 4 hours. Nil is
    /// a Mac that was off.
    private static func steps(_ percent: (_ day: Int, _ block: Int) -> Int?) -> [UsageSample] {
        (0..<14 * WeeklyProfile.blocksPerDay).compactMap { index in
            let day = index / WeeklyProfile.blocksPerDay
            return percent(day % 7, index % WeeklyProfile.blocksPerDay).map {
                UsageSample(
                    t: OfferWorld.begin.addingTimeInterval(Double(index) * 4 * hour), percents: [label: $0],
                    resets: [label: OfferWorld.begin.addingTimeInterval(Double(day / 7 + 1) * OfferWorld.week)])
            }
        }
    }

    @Test("they teach no rate, and still count as watched")
    func teachNothing() throws {
        // 5 points a block from Monday 00:00; full from Thursday 08:00 on.
        let profile = try Self.learned(Self.steps { min(100, ($0 * 6 + $1) * 5) })
        #expect(abs(profile.globalRatePerHour - 1.25) < 1e-9)
        #expect(profile.pairCount == 2 * 20)
        #expect(abs(profile.historySpan - (14 * Self.day - 4 * Self.hour)) < 1)
        // Sunday-absolute: Wednesday is 3, Thursday 4.
        #expect(profile.observedHours[Self.block(3, 5)] == 8 && profile.observedHours[Self.block(4, 1)] == 8)
        #expect(profile.observedHours[Self.block(4, 2)] == 0 && profile.observedHours[Self.block(5, 0)] == 0)
        // Every hour seen cost the same, so every other is taken to as well.
        #expect(profile.rates.allSatisfy { abs($0 - 1.25) < 1e-9 })
        #expect(abs(profile.typicalWeek - 210) < 1e-6)
        #expect(profile.weekdayShares().allSatisfy { abs($0 - 1.0 / 7) < 1e-9 })
        // Friday to Sunday were never seen below 100, and it says so.
        #expect(profile.guessedDays == [5, 6, 0] && profile.guessedBlocks.isEmpty)
        #expect(abs(profile.measuredWeek - 120) < 1e-6)
    }

    @Test("a weekday only ever seen full is an average one; one the Mac slept through stays at zero")
    func neverSeen() throws {
        // Full from Thursday 08:00 on, and the Mac off all weekend.
        let off = try Self.learned(Self.steps { $0 >= 5 ? nil : min(100, ($0 * 6 + $1) * 5) })
        #expect(off.weekdayShares()[5] > 0.15)
        // Friday's last reading spans into Saturday, no further: the gap
        // to Monday is too long to say anything.
        #expect(off.weekdayShares()[6] == 0 && off.weekdayShares()[0] == 0)
        #expect(off.guessedDays == [5])
        // Seen, and seen quiet: zero, full weekend or not.
        let quiet = try Self.learned(Self.steps { day, block in
            day == 0 ? 0 : min(100, ((day - 1) * 6 + block) * 5)
        })
        #expect(quiet.rates[Self.block(1, 0)..<Self.block(2, 0)].allSatisfy { $0 == 0 })
        #expect(quiet.weekdayShares()[0] > 0.1)
    }

    @Test("a part of the day only ever seen full is an average one")
    func neverSeenBlock() throws {
        // Full by 16:00 on the first day of every window, a new one daily.
        let samples = (0..<20 * 6).map { index in
            UsageSample(
                t: OfferWorld.begin.addingTimeInterval(Double(index) * 4 * Self.hour),
                percents: [Self.label: min(100, index % 6 * 25)],
                resets: [Self.label: OfferWorld.begin.addingTimeInterval(Double(index / 6 + 1) * Self.day)])
        }
        let profile = try Self.learned(samples)
        #expect(profile.observedHours[Self.block(1, 4)] == 0)
        #expect(abs(profile.rates[Self.block(1, 4)] - 6.25) < 1e-9)
        #expect(profile.guessedDays.isEmpty && profile.guessedBlocks == [4])
    }

    private static func typicalWeek(_ demand: Double, windowFrom anchor: String) throws -> Double {
        var world = world(demand)
        world.anchor = DigestQueryTests.iso(anchor)
        return try learned(world.samples(until: OfferWorld.begin.addingTimeInterval(42 * day))).typicalWeek
    }

    @Test("the typical week is what they would use, not the 100 they are cut off at", arguments: [
        (60.0, 3.0), (90, 3), (116, 8), (150, 20),
    ])
    func typicalWeek(demand: Double, within: Double) throws {
        for anchor in ["2027-01-13T18:00:00Z", "2027-01-16T00:00:00Z"] {
            let typical = try Self.typicalWeek(demand, windowFrom: anchor)
            #expect(abs(typical - demand) < within, "\(typical), window from \(anchor)")
        }
    }

    @Test("full before every weekend: nobody can know it is a quiet one, so it reads high")
    func weekendNeverSeen() throws {
        let typical = try Self.typicalWeek(116, windowFrom: "2027-01-11T10:00:00Z")
        #expect(typical > 116 && typical < 160)
    }

    // MARK: - A guess is never shown as a measurement

    /// The same points an hour all week, except on the days named.
    private static func profile(
        _ rate: Double, days: [Int: Double] = [:], guessedDays: Set<Int> = [], guessedBlocks: Set<Int> = []
    ) -> WeeklyProfile {
        WeeklyProfile(
            rates: (0..<WeeklyProfile.bucketCount).map { days[$0 / WeeklyProfile.blocksPerDay] ?? rate },
            observedHours: Array(repeating: 8, count: WeeklyProfile.bucketCount), globalRatePerHour: rate,
            historySpan: 28 * day, pairCount: 100, guessedDays: guessedDays, guessedBlocks: guessedBlocks,
            calendar: OfferWorld.calendar)
    }
    private static let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    @Test("the typical week is a figure only when all of it was seen")
    func typicalWeekText() {
        #expect(UsageFormatting.typicalWeekText(Self.profile(0.5)) == "≈84% of the weekly limit")
        #expect(UsageFormatting.typicalWeekText(Self.profile(0.9)) == "≈151% of the weekly limit")
        #expect(UsageFormatting.typicalWeekText(Self.profile(0.9, guessedDays: [0, 6])) == "more than 100% of the weekly limit")
        #expect(UsageFormatting.typicalWeekText(Self.profile(0.9, guessedBlocks: [5])) == "more than 100% of the weekly limit")
        // Not past 100 without the guess: then only what was seen is certain,
        // whatever the guess would add up to.
        #expect(UsageFormatting.typicalWeekText(Self.profile(0.5, guessedDays: [6])) == "at least 72% of the weekly limit")
        #expect(UsageFormatting.typicalWeekText(Self.profile(0.8, guessedDays: [0, 6])) == "at least 96% of the weekly limit")
    }

    @Test("the busiest and the quietest day are days that were seen")
    func busiestAndQuietest() throws {
        let days = [1: 0.9, 2: 0.2, 5: 1.5, 6: 0.1]
        let seen = Self.profile(0.5, days: days), all = try #require(seen.busiestAndQuietestDay)
        #expect(all.busiest == 5 && all.quietest == 6)
        #expect(UsageFormatting.weekdayText(5, in: seen, names: Self.names) == "Fridays · 36% of the week")
        let guessed = Self.profile(0.5, days: days, guessedDays: [5, 6]), rest = try #require(guessed.busiestAndQuietestDay)
        #expect(rest.busiest == 1 && rest.quietest == 2)
        // A share of a week that is partly a guess is one too.
        #expect(UsageFormatting.weekdayText(1, in: guessed, names: Self.names) == "Mondays")
        #expect(Self.profile(0.5, guessedDays: [0, 2, 3, 4, 5, 6]).busiestAndQuietestDay == nil)
    }

    /// Five weeks from Monday 10:00, full before each weekend.
    private static func fullBeforeWeekends(_ demand: Double) -> OfferWorld {
        var world = world(demand)
        world.anchor = DigestQueryTests.iso("2027-01-11T10:00:00Z")
        return world
    }

    @Test("someone full before every weekend: Settings names no weekend day and no figure", arguments: [110.0, 116, 150])
    func settingsWithoutWeekends(demand: Double) throws {
        let samples = Self.fullBeforeWeekends(demand).samples(until: OfferWorld.begin.addingTimeInterval(35 * Self.day))
        let profile = try Self.learned(samples)
        // At 150 Friday is gone too.
        #expect(profile.guessedDays.isSubset(of: [5, 6, 0]) && profile.guessedDays.contains(0))
        #expect(UsageFormatting.typicalWeekText(profile) == "more than 100% of the weekly limit")
        let days = try #require(profile.busiestAndQuietestDay)
        #expect(!profile.guessedDays.contains(days.busiest) && !profile.guessedDays.contains(days.quietest))
    }

    @Test("the extra amount leaves guessed hours out; the warning and the run-out time don't")
    func extraAmount() throws {
        let world = Self.fullBeforeWeekends(116), samples = world.samples(until: OfferWorld.begin.addingTimeInterval(42 * Self.day))
        let timeline = world.timeline(until: OfferWorld.begin.addingTimeInterval(42 * Self.day))
        var share: [Double] = []
        for offset in stride(from: 36.0, to: 39.5, by: 0.41) {
            let now = OfferWorld.begin.addingTimeInterval(offset * Self.day), have = samples.filter { $0.t <= now }
            let meter = world.meter(have, at: now), profile = try Self.learned(have)
            #expect(profile.guessedDays == [6, 0])
            var blind = profile
            blind.guessedDays = []
            func made(_ profile: WeeklyProfile) throws -> (UsagePrediction, ForecastOvershoot?) {
                let forecast = try #require(PredictionEngine.predictAll(
                    meters: [meter], samples: have, profiles: [Self.label: profile], previous: [:], now: now)[Self.label])
                return (forecast, ForecastOvershoot.estimate(
                    prediction: forecast, meter: meter, samples: have, timeline: timeline.filter { $0.t <= now },
                    pricing: OfferWorld.pricing, now: now))
            }
            let (forecast, extra) = try made(profile), (before, all) = try made(blind)
            #expect(forecast.exhaustsAt == before.exhaustsAt && forecast.exhaustsAt != nil)
            #expect(forecast.rawVerdict == .red && forecast.curve == before.curve)
            #expect(forecast.projectedUnclamped == before.projectedUnclamped)
            // Really 16 over. With the weekend guessed it would say about 50,
            // without it 8: too low, and nothing in it made up.
            let truth = world.truth(have, at: now) - 100
            let said = try #require(extra), much = try #require(all)
            #expect(much.percent > 2 * truth && said.percent < truth, "\(said.percent) of \(truth)")
            #expect(try #require(said.cost) < #require(much.cost) / 2)
            share.append(said.percent / truth)
        }
        #expect(share.count > 6 && share.reduce(0, +) / Double(share.count) > 0.3, "\(share)")
    }

    @Test("past the limit on a guess alone: a warning without an amount")
    func onlyAGuess() throws {
        // Friday 20:00 at 97, the reset on Monday 00:00, a point an hour.
        let now = OfferWorld.begin.addingTimeInterval(4 * Self.day + 20 * Self.hour), reset = OfferWorld.begin.addingTimeInterval(7 * Self.day)
        let meter = Meter(id: "w", label: Self.label, percent: 97, resetsAt: reset, level: .normal, rank: 1, limitWindow: OfferWorld.week)
        func forecast(_ profile: WeeklyProfile, lockouts: [DateInterval] = []) -> UsagePrediction {
            PredictionEngine.prediction(
                percent: 97, resetsAt: reset, ratePerHour: 0.2, windowLength: OfferWorld.week, profile: profile,
                lockouts: lockouts, now: now)
        }
        func extra(_ forecast: UsagePrediction) -> ForecastOvershoot? {
            ForecastOvershoot.estimate(
                prediction: forecast, meter: meter, samples: [], timeline: [], pricing: OfferWorld.pricing, now: now)
        }
        let known = Self.profile(1, days: [5: 0.25]), guessed = Self.profile(1, days: [5: 0.25], guessedDays: [0, 6])
        let sure = forecast(known), unsure = forecast(guessed)
        #expect(sure.guessedPoints == 0)
        #expect(abs(try #require(extra(sure)).percent - (try #require(sure.projectedUnclamped) - 100)) < 1e-9)
        #expect(unsure.exhaustsAt == sure.exhaustsAt && unsure.rawVerdict == .red && unsure.guessedPoints > 40)
        #expect(extra(unsure) == nil)
        let caption = try #require(UsageFormatting.forecastCaption(
            percent: 97, exhaustsAt: unsure.exhaustsAt, overshoot: extra(unsure), now: now, timeZone: OfferWorld.calendar.timeZone))
        #expect(caption.hasPrefix("runs out") && !caption.contains("extra") && !caption.contains("over"))
        #expect(UsageFormatting.projectedText(unsure, overshoot: extra(unsure)) == "100%")
        #expect(UsageFormatting.projectedText(sure, overshoot: extra(sure)) == "\(Int(sure.projectedUnclamped!.rounded()))%")
        // Nothing is expected while a shorter limit is full, so nothing guessed.
        let saturday = DateInterval(start: OfferWorld.begin.addingTimeInterval(5 * Self.day), duration: Self.day)
        let locked = forecast(guessed, lockouts: [saturday])
        #expect(abs(locked.guessedPoints - unsure.guessedPoints / 2) < 2)
    }

    // MARK: - The forecast

    struct Checks {
        var errors: [Double] = [], missed = 0, runsOut = 0, falseAlarms = 0, fine = 0
        var mean: Double { errors.reduce(0, +) / Double(max(1, errors.count)) }
    }
    private static func check(_ world: OfferWorld, days: ClosedRange<Double>, watchedFrom: Double = 0) throws -> Checks {
        let samples = world.samples(until: OfferWorld.begin.addingTimeInterval(days.upperBound * day))
            .filter { $0.t >= OfferWorld.begin.addingTimeInterval(watchedFrom * day) }
        var out = Checks()
        for offset in stride(from: days.lowerBound, to: days.upperBound, by: 0.41) {
            let now = OfferWorld.begin.addingTimeInterval(offset * day)
            let have = samples.filter { $0.t <= now }, meter = world.meter(have, at: now)
            guard let percent = meter.percent, percent < 100,
                  now.timeIntervalSince(world.windowStart(now)) > day / 2 else { continue }
            let made = try #require(PredictionEngine.predictAll(
                meters: [meter], samples: have, profiles: [label: learned(have)], previous: [:], now: now)[label])
            let truth = world.truth(have, at: now)
            out.errors.append(try #require(made.projectedUnclamped) - truth)
            if truth >= 100 {
                out.runsOut += 1
                if made.rawVerdict != .red { out.missed += 1 }
            } else {
                out.fine += 1
                if made.rawVerdict == .red { out.falseAlarms += 1 }
            }
        }
        return out
    }

    /// Days that differ, by a third up or down in most of them.
    private static let uneven: @Sendable (Date) -> Double = {
        [1, 1.4, 0.6, 1.8, 1, 0.3, 1.2, 0.9, 1.1][Int($0.timeIntervalSince(OfferWorld.begin) / OfferWorld.day) % 9]
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let demand: Double
        /// The mean error may be this far below, and this many run-outs missed.
        /// Learned from hours at 100% as well, each of these was further off
        /// (the mean error is the last number).
        let even: Double, uneven: Double, missed: Int
        var testDescription: String { "would use \(Int(demand))%" }
    }
    @Test("someone who runs out every week is told so", arguments: [
        Case(demand: 105, even: 3, uneven: 9, missed: 18),  // -13, 21 missed
        Case(demand: 116, even: 7, uneven: 13, missed: 12),  // -21, 18 missed
        Case(demand: 150, even: 5, uneven: 15, missed: 0),  // -49, 11 missed
    ])
    func runsOut(test: Case) throws {
        let even = try Self.check(Self.world(test.demand), days: 28...42)
        #expect(even.errors.count > 20 && even.mean > -test.even && even.mean < 1, "\(even.mean)")
        let uneven = try Self.check(Self.world(test.demand, work: Self.uneven), days: 28...42)
        #expect(uneven.errors.count > 20 && uneven.mean > -test.uneven && uneven.mean < 1, "\(uneven.mean)")
        #expect(uneven.missed <= test.missed, "\(uneven.missed) of \(uneven.runsOut)")
    }

    @Test("a new install learns it from its first two weeks", arguments: [116.0, 150])
    func newInstall(demand: Double) throws {
        let young = try Self.check(Self.world(demand), days: 35...49, watchedFrom: 21)
        #expect(abs(young.mean) < 2 && young.missed == 0 && young.runsOut > 20, "\(young.mean)")
    }

    @Test("the price: whoever cuts down is expected to use more for a while")
    func cutsDown() throws {
        let from = OfferWorld.begin.addingTimeInterval(30.75 * Self.day)
        let down = try Self.check(Self.world(116, work: { $0 < from ? 1 : 0.75 }), days: 31...49)
        #expect(down.mean > 0 && down.mean < 14, "\(down.mean)")
        #expect(down.falseAlarms <= 4 && down.fine > 30, "\(down.falseAlarms) of \(down.fine)")
    }

    @Test("ran out, was reset two hours later: both corrections together")
    func resetWhenFull() throws {
        var world = Self.world(150)
        let start = DigestQueryTests.iso("2027-02-10T18:00:00Z"), end = start.addingTimeInterval(OfferWorld.week)
        let full = try #require(world.samples(until: end).first { $0.t > start && $0.percents[Self.label] == 100 })
        let reset = full.t.addingTimeInterval(2 * Self.hour)
        world.resetUsedAt = reset
        let from = reset.addingTimeInterval(Self.hour).timeIntervalSince(OfferWorld.begin) / Self.day
        let after = try Self.check(world, days: from...(from + 2))
        #expect(after.errors.count >= 4 && abs(after.mean) < 8, "\(after.mean) \(after.errors)")
    }
}
