import Foundation
import Testing

@testable import UsageCore

/// Forecasts while a vendor's offer runs, on invented people (`OfferWorld`).
/// Errors are forecast minus what really happens, in points: a plus is a
/// false warning, a minus a false calm.
@Suite("Forecast: while an offer runs")
struct OfferPaceTests {
    private static let day = OfferWorld.day, offer = OfferWorld.offer
    private static let back = offer.start.addingTimeInterval(7 * day)
    private static let quietWeek: @Sendable (Date) -> Double = {
        offer.start <= $0 && $0 < back ? 0.5 : 1
    }
    private static let twice: @Sendable (Date) -> Double = { offer.contains($0) ? 2 : 1 }

    enum Rule { case none, measured, withoutTokens, full }

    struct Moment {
        let now: Date
        let reset: Date
        let truth: Double
        let made: [Rule: UsagePrediction]
        let pace: OfferPace
        func error(_ rule: Rule) -> Double { (made[rule]?.projectedUnclamped ?? .nan) - truth }
    }

    /// The same samples forecast under each rule, `every` hours.
    private static func moments(
        _ world: OfferWorld, from: Date, to: Date, every hours: Double,
        rules: [Rule] = [.none, .measured]
    ) -> [Moment] {
        let samples = world.samples(until: to), timeline = world.timeline(until: to)
        let spans = [OfferSpan(interval: offer, multiplier: world.multiplier)]
        return stride(from: 0, to: to.timeIntervalSince(from), by: hours * 3600).compactMap { offset in
            let now = from.addingTimeInterval(offset)
            let have = samples.filter { $0.t <= now }, meter = world.meter(have, at: now)
            guard let percent = meter.percent, percent < 100,
                  let profile = WeeklyProfile.build(
                      samples: have, label: world.label, excluding: [offer], calendar: OfferWorld.calendar)
            else { return nil }
            func pace(_ rule: Rule) -> OfferPace {
                switch rule {
                case .none: return .none
                case .full:
                    return OfferPace(shares: [.init(interval: offer, value: 1 / (world.multiplier ?? 1))])
                case .measured, .withoutTokens:
                    return OfferPace.measure(
                        meters: [meter], offers: spans, samples: have, profiles: [world.label: profile],
                        timeline: rule == .measured ? timeline.filter { $0.t <= now } : [],
                        pricing: OfferWorld.pricing, now: now)[world.label] ?? .none
                }
            }
            let made = rules.reduce(into: [Rule: UsagePrediction]()) {
                $0[$1] = PredictionEngine.predictAll(
                    meters: [meter], samples: have, profiles: [world.label: profile], previous: [:],
                    offers: [world.label: pace($1)], now: now)[world.label]
            }
            return Moment(
                now: now, reset: meter.resetsAt!, truth: world.truth(have, at: now), made: made,
                pace: pace(.measured))
        }
    }

    private static func mean(_ moments: [Moment], _ rule: Rule) -> Double {
        moments.reduce(0) { $0 + $1.error(rule) } / Double(moments.count)
    }
    private static func worst(_ moments: [Moment], _ rule: Rule) -> Double {
        moments.map { abs($0.error(rule)) }.max() ?? 0
    }

    // MARK: - What it is for

    struct Person: Sendable, CustomTestStringConvertible {
        let name: String
        let world: OfferWorld
        var testDescription: String { name }
    }
    static let people: [Person] = [
        Person(name: "usual habits", world: OfferWorld()),
        Person(name: "works twice as much", world: OfferWorld(work: twice)),
        Person(name: "the offer doesn't touch this limit", world: OfferWorld(price: 1)),
        Person(name: "quiet week, covered", world: OfferWorld(work: quietWeek)),
        Person(name: "quiet week, not covered", world: OfferWorld(price: 1, work: quietWeek)),
        Person(name: "3x", world: OfferWorld(multiplier: 3, price: 1.0 / 3)),
        Person(name: "1.5x", world: OfferWorld(multiplier: 1.5, price: 1 / 1.5)),
        Person(name: "half its hours", world: OfferWorld(price: 0.75)),
        Person(name: "heavy", world: OfferWorld(pointsPerHour: 1.9)),
        Person(name: "reset used", world: OfferWorld(resetUsedAt: offer.start.addingTimeInterval(1.2 * day))),
        Person(name: "reset used, twice the work", world: OfferWorld(
            work: twice, resetUsedAt: offer.start.addingTimeInterval(1.2 * day))),
    ]

    @Test("usual habits: far too high without the fix, right with it", arguments: [2.0, 3, 1.5])
    func usualHabits(multiplier: Double) {
        let world = OfferWorld(multiplier: multiplier, price: 1 / multiplier)
        let moments = Self.moments(
            world, from: Self.offer.start.addingTimeInterval(3 * Self.day),
            to: Self.offer.end.addingTimeInterval(-6 * 3600), every: 13)
        #expect(Self.mean(moments, .none) > 6 && Self.worst(moments, .none) > 18)
        #expect(abs(Self.mean(moments, .measured)) < 1 && Self.worst(moments, .measured) < 5)
        // The first day has little to go on, and may still warn.
        let first = Self.moments(
            world, from: Self.offer.start.addingTimeInterval(2 * 3600),
            to: Self.offer.start.addingTimeInterval(3 * Self.day), every: 7)
        #expect(Self.mean(first, .measured) < Self.mean(first, .none) * 0.6)
    }

    @Test("someone who works twice as much because of it isn't told to relax")
    func twiceTheWork() {
        let moments = Self.moments(
            OfferWorld(work: Self.twice), from: Self.offer.start.addingTimeInterval(3600),
            to: Self.offer.end, every: 13, rules: [.none, .measured, .full])
        // Believing the label alone would.
        #expect(Self.mean(moments, .full) < -10)
        #expect(abs(Self.mean(moments, .measured) - Self.mean(moments, .none)) < 0.5)
        #expect(moments.allSatisfy { $0.error(.measured) > $0.error(.none) - 2 })
    }

    @Test("a quiet week isn't taken for the offer where the offer doesn't count")
    func quietWeekNotCovered() {
        // Their windows turn over a day before they are back.
        let world = OfferWorld(
            anchor: Self.back.addingTimeInterval(-Self.day), price: 1, work: Self.quietWeek)
        let moments = Self.moments(
            world, from: Self.back.addingTimeInterval(3600),
            to: Self.back.addingTimeInterval(3 * Self.day), every: 5,
            rules: [.none, .measured, .withoutTokens])
        #expect(moments.allSatisfy { abs($0.error(.measured) - $0.error(.none)) < 2 })
        // Nothing to compare the price of a token with: exactly the forecast
        // without an offer, never a guess.
        #expect(moments.allSatisfy { $0.made[.withoutTokens] == $0.made[.none] })
    }

    @Test("a quiet week the offer does cover is still corrected")
    func quietWeekCovered() {
        let world = OfferWorld(anchor: Self.back.addingTimeInterval(-Self.day), work: Self.quietWeek)
        let moments = Self.moments(
            world, from: Self.back.addingTimeInterval(3600),
            to: Self.back.addingTimeInterval(3 * Self.day), every: 5)
        #expect(Self.mean(moments, .none) > 15)
        #expect(abs(Self.mean(moments, .measured)) < 3)
    }

    @Test("time away says nothing about the offer")
    func away() {
        let gone: @Sendable (Date) -> Double = {
            Self.offer.start <= $0 && $0 < Self.offer.start.addingTimeInterval(4 * Self.day) ? 0 : 1
        }
        let moments = Self.moments(
            OfferWorld(price: 1, work: gone), from: Self.offer.start.addingTimeInterval(4.1 * Self.day),
            to: Self.offer.start.addingTimeInterval(8 * Self.day), every: 11)
        #expect(moments.allSatisfy { abs($0.error(.measured) - $0.error(.none)) < 2 })
    }

    // MARK: - The vendor's one-time reset

    @Test("a reset inside the window: the rises are added up, never end minus start", arguments: [1.0, 2])
    func resetUsed(work: Double) throws {
        let used = Self.offer.start.addingTimeInterval(1.2 * Self.day)
        let busy: @Sendable (Date) -> Double = { Self.offer.contains($0) ? work : 1 }
        let end = OfferWorld().windowStart(used).addingTimeInterval(OfferWorld.week - 3600)
        let with = Self.moments(
            OfferWorld(work: busy, resetUsedAt: used), from: used.addingTimeInterval(3600), to: end, every: 5)
        let without = Self.moments(
            OfferWorld(work: busy), from: used.addingTimeInterval(3600), to: end, every: 5)
        try #require(with.count > 5 && with.count == without.count)
        for (a, b) in zip(with, without) {
            // The point under way when the reset came is lost, no more.
            let shares = [a, b].map { $0.pace.shares.first?.value ?? 1 }
            #expect(abs(shares[0] - shares[1]) < 0.08)
            // What is left of this window: no falser a calm than without the fix.
            #expect(a.error(.measured) > min(a.error(.none), 0) - 4)
        }
        // The windows after it are as right as if the reset had never been used.
        let later = Self.moments(
            OfferWorld(work: busy, resetUsedAt: used), from: end.addingTimeInterval(7200),
            to: Self.offer.end, every: 13)
        #expect(abs(Self.mean(later, .measured)) < 2)
        if work == 1 { #expect(Self.mean(later, .none) > 6) }
    }

    // MARK: - The 5-hour limit

    /// One whose window the offer ends in the middle of.
    private static func session(pointsPerHour: Double, resetUsedAt: Date? = nil) -> OfferWorld {
        OfferWorld(
            label: "Session", step: 300, window: 5 * 3600, pointsPerHour: pointsPerHour,
            anchor: offer.end.addingTimeInterval(-2.5 * 3600), resetUsedAt: resetUsedAt)
    }

    @Test("a 5-hour window crossing the end: later hours count in full")
    func sessionCrossingTheEnd() throws {
        let before = Self.offer.end.addingTimeInterval(-300)
        let calm = try #require(Self.moments(
            Self.session(pointsPerHour: 12), from: before, to: Self.offer.end, every: 1).first)
        #expect(calm.error(.none) < -12)
        #expect(abs(calm.error(.measured)) < 4)
        // 100 is only reached after the end, and only at the full price. (The
        // share is given: someone who keeps running out has a capped week to
        // measure against, so theirs comes out cautious.)
        let busy = try #require(Self.moments(
            Self.session(pointsPerHour: 36), from: before, to: Self.offer.end, every: 1,
            rules: [.none, .full]).first)
        #expect(busy.made[.none]?.exhaustsAt == nil)
        let runsOut = try #require(busy.made[.full]?.exhaustsAt)
        #expect(runsOut > Self.offer.end.addingTimeInterval(2 * 3600) && runsOut < busy.reset)
        let curve = try #require(busy.made[.full]?.curve)
        #expect(zip(curve, curve.dropFirst()).allSatisfy { $0.t <= $1.t && $0.percent <= $1.percent })
        // Once it is over, the recent rate is restated instead of halved.
        let after = try #require(Self.moments(
            Self.session(pointsPerHour: 12), from: Self.offer.end.addingTimeInterval(600),
            to: Self.offer.end.addingTimeInterval(900), every: 1).first)
        #expect(after.error(.none) < -6 && abs(after.error(.measured)) < 4)
    }

    @Test("a 5-hour window inside the offer is forecast as before, a reset in it too")
    func sessionInside() throws {
        let used = Self.offer.start.addingTimeInterval(2 * Self.day + 3600)
        for world in [Self.session(pointsPerHour: 12), Self.session(pointsPerHour: 12, resetUsedAt: used)] {
            for moment in Self.moments(
                world, from: used.addingTimeInterval(900), to: used.addingTimeInterval(3 * 3600), every: 0.7) {
                #expect(!moment.pace.isNone)
                #expect(abs(moment.error(.none) - moment.error(.measured)) < 1e-9)
            }
        }
    }

    // MARK: - What always holds

    @Test("the fix stays within what the offer can explain", arguments: people)
    func bounds(person: Person) {
        let most = 1 / (person.world.multiplier ?? 1), offer = Self.offer
        let moments = Self.moments(
            person.world, from: offer.start.addingTimeInterval(1800),
            to: offer.end.addingTimeInterval(10 * Self.day), every: 19, rules: [.none, .measured, .full])
        #expect(moments.count > 15)
        for moment in moments {
            // 1. A share is never less than the offer's, never more than all.
            #expect(moment.pace.shares.allSatisfy { most <= $0.value && $0.value < 1 })
            let (none, fixed, full) = (moment.error(.none), moment.error(.measured), moment.error(.full))
            if moment.reset <= offer.end {
                // 2. The window ends in the offer: never above the forecast
                // without it, never below the label's.
                #expect(fixed <= none + 1e-9 && fixed >= full - 1e-9, "\(moment.now)")
            } else if moment.reset.addingTimeInterval(-OfferWorld.week) < offer.end {
                // 3. It crosses the end: later hours count in full, so the
                // fix may be right to go higher. Between the two.
                #expect(fixed <= max(none, full) + 0.5 && fixed >= min(none, full) - 0.5, "\(moment.now)")
            } else {
                // 4. It began after the offer: the very same forecast.
                #expect(moment.made[.measured] == moment.made[.none])
            }
        }
    }

    @Test("nothing usable to go on is no offer at all")
    func nothingToGoOn() throws {
        let world = OfferWorld(), now = Self.offer.start.addingTimeInterval(5 * Self.day)
        let samples = world.samples(until: now), timeline = world.timeline(until: now)
        let profile = try #require(WeeklyProfile.build(
            samples: samples, label: world.label, excluding: [Self.offer], calendar: OfferWorld.calendar))
        func measured(
            _ interval: DateInterval = Self.offer, multiplier: Double? = 2, samples: [UsageSample] = samples,
            timeline: [TokenSlot] = timeline, pricing: PricingTable = OfferWorld.pricing,
            profiles: [String: WeeklyProfile] = [world.label: profile]
        ) -> Bool {
            !OfferPace.measure(
                meters: [world.meter(samples, at: now)],
                offers: [OfferSpan(interval: interval, multiplier: multiplier)], samples: samples,
                profiles: profiles, timeline: timeline, pricing: pricing, now: now).isEmpty
        }
        #expect(measured())
        // The label gave no number, or one that slows nothing.
        #expect(!measured(multiplier: nil) && !measured(multiplier: 1) && !measured(multiplier: 0.5))
        // Not begun yet; over before this window.
        #expect(!measured(DateInterval(start: now.addingTimeInterval(60), duration: Self.day)))
        #expect(!measured(DateInterval(start: now.addingTimeInterval(-20 * Self.day), duration: Self.day)))
        // No tokens, none before the offer, or none with a price.
        let unpriced = PricingTable(rates: [:], fetchedAt: now, source: .bundled)
        #expect(!measured(timeline: []) && !measured(pricing: unpriced))
        #expect(!measured(timeline: timeline.filter { $0.t >= Self.offer.start }))
        // No learned week, or one still too young.
        #expect(!measured(profiles: [:]))
        let young = samples.filter { $0.t >= Self.offer.start.addingTimeInterval(-10 * Self.day) }
        let short = try #require(WeeklyProfile.build(
            samples: young, label: world.label, excluding: [Self.offer], calendar: OfferWorld.calendar))
        #expect(!measured(samples: young, profiles: [world.label: short]))
    }

    @Test("tokens without a price are unknown, not free")
    func unpricedTokens() throws {
        let world = OfferWorld(price: 1, work: Self.quietWeek)
        let now = Self.back.addingTimeInterval(2 * 3600)
        let samples = world.samples(until: now), timeline = world.timeline(until: now)
        let profile = try #require(WeeklyProfile.build(
            samples: samples, label: world.label, excluding: [Self.offer], calendar: OfferWorld.calendar))
        // Before the offer every other hour ran on a model nobody has priced.
        // Counted as free it would make tokens look twice as dear then, so
        // cheap now: a false calm.
        let mixed = timeline.map { slot in
            let odd = Int(slot.t.timeIntervalSince(OfferWorld.begin) / 3600) % 2 == 1
            return odd && slot.t < Self.offer.start
                ? TokenSlot(t: slot.t, model: "unlisted", tally: slot.tally) : slot
        }
        let paces = OfferPace.measure(
            meters: [world.meter(samples, at: now)], offers: [OfferSpan(interval: Self.offer, multiplier: 2)],
            samples: samples, profiles: [world.label: profile], timeline: mixed,
            pricing: OfferWorld.pricing, now: now)
        #expect((paces[world.label]?.shares.first?.value ?? 1) > 0.9)
    }

    @Test("shares cut a span where they change, and only there")
    func pieces() {
        let start = Self.offer.start, hour = 3600.0
        let pace = OfferPace(shares: [
            .init(interval: DateInterval(start: start.addingTimeInterval(5 * hour), duration: 2 * hour), value: 0.8),
            .init(interval: DateInterval(start: start, duration: 3 * hour), value: 0.5),
            .init(interval: DateInterval(start: start.addingTimeInterval(2 * hour), duration: 2 * hour), value: 0.6),
        ])
        let pieces = pace.pieces(from: start.addingTimeInterval(-hour), to: start.addingTimeInterval(6 * hour))
        #expect(pieces.map(\.share) == [1, 0.5, 0.6, 1, 0.8])
        #expect(pieces.map { $0.end.timeIntervalSince($0.start) / hour } == [1, 3, 1, 1, 1])
        #expect(pace.share(at: start.addingTimeInterval(2.5 * hour)) == 0.5)
        #expect(pace.share(at: start.addingTimeInterval(7 * hour)) == 1)
        let whole = OfferPace.none.pieces(from: start, to: start.addingTimeInterval(hour))
        #expect(whole.map(\.share) == [1] && OfferPace.none.pieces(from: start, to: start).isEmpty)
    }
}
