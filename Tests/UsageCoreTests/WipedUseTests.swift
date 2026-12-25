import Foundation
import Testing

@testable import UsageCore

/// A vendor's reset INSIDE a running week: the meter falls to 0 and the window
/// runs on. What was used before still says how the week is going.
/// Everybody here is invented (`OfferWorld`).
@Suite("Forecast: a reset inside the week")
struct WipedUseTests {
    private static let day = OfferWorld.day, hour = OfferWorld.hour, label = "Weekly"
    /// The week the resets fall in: Wednesday 18:00, after four weeks of history.
    private static let week = DateInterval(
        start: DigestQueryTests.iso("2027-02-10T18:00:00Z"), duration: OfferWorld.week)

    // MARK: - What counts as one

    /// A reading every half hour from the week's start, all with its stamp.
    private static func readings(_ percents: [Int], stamp: Date? = week.end) -> [UsageSample] {
        percents.enumerated().map { index, percent in
            UsageSample(
                t: week.start.addingTimeInterval(Double(index) * 1800), percents: [label: percent],
                resets: stamp.map { [label: $0] })
        }
    }
    private static func wiped(_ samples: [UsageSample], now: Date? = nil) -> WipedUse {
        WipedUse.inside(window: week, samples: samples, label: label, now: now ?? samples.last!.t)
    }

    @Test("a fall to 0 under the same reset time counts, each one of them")
    func counts() {
        #expect(Self.wiped(Self.readings([10, 40, 0, 0, 3])) == WipedUse(points: 40))
        #expect(Self.wiped(Self.readings([10, 40, 0, 12, 0, 1])) == WipedUse(points: 52))
        // The API restates the stamp with sub-second noise.
        var jittered = Self.readings([10, 40, 0, 3])
        jittered[2] = UsageSample(
            t: jittered[2].t, percents: [Self.label: 0],
            resets: [Self.label: Self.week.end.addingTimeInterval(0.4)])
        #expect(Self.wiped(jittered).points == 40)
        // Nothing after `now` is known yet.
        #expect(Self.wiped(Self.readings([10, 40, 0]), now: Self.week.start.addingTimeInterval(1800)) == .none)
    }

    @Test("a correction, a small fall and a wrong 0 don't")
    func doesNotCount() {
        #expect(Self.wiped(Self.readings([10, 40, 39, 41])) == .none)
        #expect(Self.wiped(Self.readings([10, 40, 7, 8])) == .none)
        #expect(Self.wiped(Self.readings([1, 4, 0, 0])) == .none)
        // Back at its old level within the hour, after one 0 or two.
        #expect(Self.wiped(Self.readings([10, 40, 0, 40, 41])) == .none)
        #expect(Self.wiped(Self.readings([10, 40, 0, 0, 41])) == .none)
        // Back there after a day's work is a reset all the same.
        #expect(Self.wiped(Self.readings([10, 40, 0, 0, 0, 20, 41])).points == 40)
    }

    @Test("a window that began early wiped nothing of this one")
    func newWindow() {
        let before = Self.readings([10, 40], stamp: Self.week.end.addingTimeInterval(-3 * Self.day))
        let after = Self.readings([0, 0, 0, 2]).dropFirst(2)
        #expect(Self.wiped(before + after) == .none)
        // Nor did the one before it, whose last reading lands on the boundary.
        let boundary = Self.readings([80], stamp: Self.week.start)
        #expect(Self.wiped(boundary + Self.readings([0, 0, 2]).dropFirst()) == .none)
        // Records from before the stamps can't tell the two apart.
        #expect(Self.wiped(Self.readings([10, 40, 0, 2], stamp: nil)) == .none)
    }

    /// One reading, `days` into the week; its own reset time unless told.
    private static func reading(_ days: Double, _ percent: Int, stamp: Date = week.end) -> UsageSample {
        UsageSample(
            t: week.start.addingTimeInterval(days * day), percents: [label: percent], resets: [label: stamp])
    }

    @Test("the first reading of the week is already 100")
    func fullOnFirstSight() {
        // The Mac was off until then: full from there on, not from the start.
        #expect(Self.wiped([Self.reading(3, 100), Self.reading(3.5, 100), Self.reading(4, 0), Self.reading(4.1, 0)])
            == WipedUse(points: 100, full: [DateInterval(
                start: Self.week.start.addingTimeInterval(3 * Self.day), duration: Self.day)]))
        // The poll on the boundary still reads the week before. Its 100 says
        // nothing about this one, however long the next reading takes.
        let old = Self.reading(0, 100, stamp: Self.week.start)
        #expect(Self.wiped([old, Self.reading(3, 100), Self.reading(4, 0), Self.reading(4.1, 0)])
            == WipedUse(points: 100, full: [DateInterval(
                start: Self.week.start.addingTimeInterval(3 * Self.day), duration: Self.day)]))
        #expect(Self.wiped([old, Self.reading(0.1, 0), Self.reading(1, 20)]) == .none)
    }

    @Test("readings of another window in between change nothing")
    func otherWindowBetween() {
        let other = Self.week.end.addingTimeInterval(-2 * Self.day)
        #expect(Self.wiped([
            Self.reading(1, 100), Self.reading(1.1, 3, stamp: other), Self.reading(1.2, 100),
            Self.reading(1.3, 0), Self.reading(1.4, 0),
        ]) == WipedUse(points: 100, full: [DateInterval(
            start: Self.week.start.addingTimeInterval(Self.day), end: Self.week.start.addingTimeInterval(1.3 * Self.day))]))
        #expect(Self.wiped([
            Self.reading(1, 40), Self.reading(1.1, 0, stamp: other), Self.reading(1.2, 41), Self.reading(1.3, 42),
        ]) == .none)
    }

    @Test("the poll after a reset has no reset time, and the reading before may have none either")
    func missingStamp() {
        var samples = Self.readings([10, 40, 0, 0, 2])
        for index in 2...3 { samples[index] = UsageSample(t: samples[index].t, percents: samples[index].percents) }
        #expect(Self.wiped(samples).points == 40)
        // The stamp to carry was last given before the window's start: a
        // provider that names the next window's end while the old one runs.
        let early = UsageSample(
            t: Self.week.start.addingTimeInterval(-600), percents: [Self.label: 0],
            resets: [Self.label: Self.week.end])
        for index in 0...1 { samples[index] = UsageSample(t: samples[index].t, percents: samples[index].percents) }
        #expect(Self.wiped([early] + samples).points == 40)
    }

    @Test("hours at 100% before the reset are full, unless the 100 was taken back")
    func full() {
        let start = Self.week.start
        func span(_ from: Double, _ to: Double) -> DateInterval {
            DateInterval(start: start.addingTimeInterval(from * 1800), end: start.addingTimeInterval(to * 1800))
        }
        #expect(Self.wiped(Self.readings([90, 100, 100, 100, 0, 2])) == WipedUse(points: 100, full: [span(1, 4)]))
        // Corrected to 99, then full again: only from there on.
        #expect(Self.wiped(Self.readings([100, 99, 99, 100, 0, 2])) == WipedUse(points: 100, full: [span(3, 4)]))
        #expect(Self.wiped(Self.readings([100, 99, 99, 0, 2])) == WipedUse(points: 99))
        // A wrong 0 in between doesn't end it.
        #expect(Self.wiped(Self.readings([90, 100, 0, 100, 100, 0, 0, 0, 0])) == WipedUse(points: 100, full: [span(1, 5)]))
        #expect(Self.wiped(Self.readings([100, 0, 0, 0, 100, 0, 0, 0])) == WipedUse(points: 200, full: [span(0, 1), span(4, 5)]))
    }

    // MARK: - The forecast

    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        var world = OfferWorld()
        /// Days of history when the week opens; nil is all four weeks.
        var young: Double?
        /// Another reset this many days into the week, before the world's own.
        var earlier: Double?
        /// The mean error may be this large on the first day, and later on.
        let first: Double, later: Double
        var testDescription: String { name }
    }
    /// This week's work against the usual one.
    private static func busy(_ factor: Double) -> @Sendable (Date) -> Double {
        { week.contains($0) ? factor : 1 }
    }
    private static let after = week.start.addingTimeInterval(2.7 * day)

    struct Errors {
        var with: [Double] = [], without: [Double] = []
        static func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(1, values.count)) }
        static func worst(_ values: [Double]) -> Double { values.map(abs).max() ?? 0 }
    }

    /// Forecast minus what really happens, in points, `hours` after the reset,
    /// with what it wiped and without.
    private static func errors(_ test: Case, hours: ClosedRange<Double>) throws -> Errors {
        let reset = try #require(test.world.resetUsedAt)
        var samples = test.world.samples(until: week.end).filter { sample in
            test.young.map { sample.t >= week.start.addingTimeInterval(-$0 * day) } ?? true
        }
        if let earlier = test.earlier.map({ week.start.addingTimeInterval($0 * day) }) {
            let before = try #require(samples.last { $0.t < earlier }?.percents[label])
            #expect(before > 10)
            samples = samples.map { sample in
                guard sample.t >= earlier, sample.t < reset, let percent = sample.percents[label] else { return sample }
                return UsageSample(
                    t: sample.t, percents: [label: max(0, percent - before)], resets: sample.resets)
            }
        }
        var out = Errors()
        for offset in stride(from: hours.lowerBound, through: hours.upperBound, by: 2.5) {
            let now = reset.addingTimeInterval(offset * hour)
            guard now < week.end.addingTimeInterval(-hour) else { break }
            let have = samples.filter { $0.t <= now }, meter = test.world.meter(have, at: now)
            guard let percent = meter.percent, percent < 100 else { continue }
            let profile = try #require(
                WeeklyProfile.build(samples: have, label: label, calendar: OfferWorld.calendar))
            #expect(profile.isReady == (test.young == nil))
            let with = try #require(PredictionEngine.predictAll(
                meters: [meter], samples: have, profiles: [label: profile], previous: [:], now: now)[label])
            let without = PredictionEngine.prediction(
                percent: percent, resetsAt: meter.resetsAt, ratePerHour: with.ratePerHour,
                windowLength: OfferWorld.week, profile: profile, now: now)
            let truth = test.world.truth(have, at: now)
            out.with.append(try #require(with.projectedUnclamped) - truth)
            out.without.append(try #require(without.projectedUnclamped) - truth)
        }
        return out
    }

    static let cases: [Case] = {
        func world(_ factor: Double = 1, reset: Date = after) -> OfferWorld {
            OfferWorld(work: busy(factor), resetUsedAt: reset)
        }
        // Full, and reset two hours later.
        let twice = OfferWorld(work: busy(2)).samples(until: week.end)
        let full = twice.first { week.contains($0.t) && $0.percents[label] == 100 }!.t
        return [
            Case(name: "a usual week", world: world(), first: 2, later: 2),
            Case(name: "1.6 times as busy", world: world(1.6), first: 26, later: 13.5),
            Case(name: "ran out in a week twice as busy, reset 2 hours later",
                 world: world(2, reset: full.addingTimeInterval(2 * hour)), first: 17, later: 7),
            Case(name: "new install", world: world(), young: 3, first: 6, later: 12),
            Case(name: "new install, 1.6 times as busy", world: world(1.6), young: 3, first: 7, later: 18),
        ]
    }()

    @Test("closer than counting only what the meter shows, on the first day and after it", arguments: cases)
    func closer(test: Case) throws {
        for (hours, most) in [(1.0...24, test.first), (24.0...168, test.later)] {
            let errors = try Self.errors(test, hours: hours)
            let (with, without) = (Errors.mean(errors.with), Errors.mean(errors.without))
            #expect(errors.with.count >= 9)
            #expect(abs(with) < most && abs(with) < abs(without) * 0.85, "\(with), was \(without)")
            #expect(Errors.worst(errors.with) < Errors.worst(errors.without))
            // Counting more use can only raise a forecast, never calm it.
            #expect(zip(errors.with, errors.without).allSatisfy { $0 >= $1 - 1e-9 })
        }
    }

    @Test("two resets in one week: what each of them wiped, together what one would have")
    func twoResets() throws {
        let world = OfferWorld(resetUsedAt: Self.after)
        for young in [nil, 3.0] {
            let once = try Self.errors(Case(name: "one", world: world, young: young, first: 0, later: 0), hours: 1...168)
            let twice = try Self.errors(
                Case(name: "two", world: world, young: young, earlier: 1.2, first: 0, later: 0), hours: 1...168)
            #expect(once.with.count == twice.with.count && once.with.count > 30)
            // The two halves are rounded down each: a point, spread over days.
            #expect(zip(once.with, twice.with).allSatisfy { abs($0 - $1) < 3 }, "\(young ?? 28) days")
        }
    }

    @Test("a new install whose first reading ever is 100, reset later")
    func newInstallFullOnFirstSight() throws {
        // Three days into the week, full for a day, then 10 points in 10 hours.
        let samples = [Self.reading(3, 100), Self.reading(4, 100)] + (0...20).map {
            Self.reading(4.01 + Double($0) / 48, $0 / 2)
        }
        let now = samples.last!.t, meter = OfferWorld().meter(samples, at: now)
        let made = try #require(PredictionEngine.predictAll(
            meters: [meter], samples: samples, profiles: [:], previous: [:], now: now)[Self.label])
        // 110 points over the hours it wasn't full, the ones before the first
        // reading included.
        let hours = now.timeIntervalSince(Self.week.start) / 3600 - 1.01 * 24
        #expect(abs(try #require(made.baselineRatePerHour) - 110 / hours) < 1e-6)
        let projected = try #require(made.projectedUnclamped)
        #expect(made.basis == .windowAverage)
        // Ten now, and that pace to the week's end.
        let left = Self.week.end.timeIntervalSince(now) / 3600
        #expect(abs(projected - (10 + 110 / hours * left)) < 1, "\(projected)")
    }

    @Test("a week half as busy pays for it with a point or so")
    func quietWeek() throws {
        let test = Case(
            name: "half as busy", world: OfferWorld(work: Self.busy(0.5), resetUsedAt: Self.after), first: 0, later: 0)
        let errors = try Self.errors(test, hours: 1...168)
        let raised = zip(errors.with, errors.without).map { $0 - $1 }
        #expect(raised.allSatisfy { $0 < 1.5 }, "\(raised)")
    }

    @Test("a window full almost from its start has no pace to divide by nothing")
    func fullFromTheStart() throws {
        // A new install: 100 within ten minutes, full for a day, then reset.
        let start = Self.week.start
        let samples = [(0.0, 0), (600, 100), (Self.day, 100), (Self.day + 300, 0), (Self.day + 900, 0)].map {
            UsageSample(
                t: start.addingTimeInterval($0.0), percents: [Self.label: $0.1], resets: [Self.label: Self.week.end])
        }
        let now = samples.last!.t, meter = OfferWorld().meter(samples, at: now)
        #expect(Self.wiped(samples).full.map(\.duration) == [Self.day - 300])
        let made = try #require(PredictionEngine.predictAll(
            meters: [meter], samples: samples, profiles: [:], previous: [:], now: now)[Self.label])
        // 100 points over half an hour, the least a pace is ever taken over.
        #expect(made.baselineRatePerHour == 200 && made.basis == .windowAverage)
    }

    @Test("a 5-hour limit is forecast from its recent rate alone, reset or not")
    func session() throws {
        let label = "Session", start = Self.week.start, reset = start.addingTimeInterval(5 * Self.hour)
        func made(_ percents: [Int?]) throws -> UsagePrediction {
            let samples = percents.enumerated().compactMap { index, percent in
                percent.map {
                    UsageSample(
                        t: start.addingTimeInterval(3600 + Double(index) * 600), percents: [label: $0],
                        resets: [label: reset])
                }
            }
            let meter = OfferWorld(label: label, window: 5 * Self.hour, anchor: start)
                .meter(samples, at: samples.last!.t)
            return try #require(PredictionEngine.predictAll(
                meters: [meter], samples: samples, profiles: [:], previous: [:], now: samples.last!.t)[label])
        }
        #expect(try made([80, 80, 0, 4, 8]) == made([nil, nil, 0, 4, 8]))
    }

    @Test("a reset during an offer: what it wiped is weighed at the offer's share")
    func duringAnOffer() throws {
        let offer = OfferWorld.offer, used = offer.start.addingTimeInterval(1.2 * Self.day)
        let world = OfferWorld(work: { offer.contains($0) ? 2 : 1 }, resetUsedAt: used)
        let pace = OfferPace(shares: [.init(interval: offer, value: 0.5)])
        let now = used.addingTimeInterval(6 * Self.hour), have = world.samples(until: now)
        let profile = try #require(WeeklyProfile.build(
            samples: have, label: Self.label, excluding: [offer], calendar: OfferWorld.calendar))
        let start = world.windowStart(now), percent = try #require(have.last?.percents[Self.label])
        let wiped = WipedUse.inside(
            window: DateInterval(start: start, duration: OfferWorld.week), samples: have, label: Self.label, now: now)
        #expect(wiped.points > 30 && wiped.full.isEmpty)
        func factor(_ wiped: WipedUse, _ offers: OfferPace) -> Double {
            profile.paceFactor(percent: percent, windowStart: start, offers: offers, wiped: wiped, now: now)
        }
        // Twice the work at half the price is the usual week's points: the
        // meter alone says idle, the label alone says twice as busy.
        #expect(factor(.none, pace) < 0.7)
        #expect(abs(factor(wiped, .none) - 1) < 0.1)
        #expect(factor(wiped, pace) > factor(wiped, .none))
    }
}
