import Foundation
import Testing

@testable import UsageCore

/// The forecasts of invented people who never reach 100% and whose limits
/// never reset inside a window, saved from the engine as it was in 7592a7b.
/// What a reset wiped and what hours at 100% teach (`docs/MEASUREMENT.md`,
/// Predictions) is none of their business: these must not move.
@Suite("Forecast: never full, never reset, no change")
struct ForecastUntouchedTests {
    struct Person: Sendable {
        let name: String
        var limits: [OfferWorld]
        var calendar = OfferWorld.calendar
        /// What this person's Mac recorded of the invented readings.
        var recorded: @Sendable ([UsageSample]) -> [UsageSample] = { $0 }
    }

    private static let day = OfferWorld.day, hour = OfferWorld.hour
    private static let uneven: @Sendable (Date) -> Double = {
        [1, 1.3, 0.6, 1.4, 1, 0.3, 1.2, 0.9, 1.5][Int($0.timeIntervalSince(OfferWorld.begin) / day) % 9]
    }
    private static let kolkata: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }()

    static let people: [Person] = [
        Person(name: "three limits", limits: [
            OfferWorld(label: "Session", window: 5 * 3600, pointsPerHour: 13, work: uneven),
            OfferWorld(label: "Weekly", pointsPerHour: 1.1, work: uneven),
            OfferWorld(label: "Scoped", pointsPerHour: 0.5, work: uneven),
        ]),
        // As close as it gets: 99 in most weeks.
        Person(name: "nearly full", limits: [OfferWorld(pointsPerHour: 1.63)]),
        Person(name: "light", limits: [OfferWorld(pointsPerHour: 0.2, work: uneven)]),
        Person(name: "elsewhere", limits: [OfferWorld(pointsPerHour: 1.2, work: uneven)], calendar: kolkata),
        // Never seen from Friday evening to Monday morning: those hours were
        // not used, which is not the same as not known.
        Person(name: "off at weekends", limits: [OfferWorld(pointsPerHour: 1.2, work: uneven)]) { samples in
            samples.filter {
                let into = $0.t.timeIntervalSince(OfferWorld.begin).truncatingRemainder(dividingBy: OfferWorld.week)
                return into >= 10 * hour && into <= 4 * day + 20 * hour
            }
        },
        // Falls that aren't resets: a point or six taken back, and a window
        // that hardly began reading 0 again.
        Person(name: "corrected", limits: [OfferWorld(pointsPerHour: 1.2, work: uneven)]) { samples in
            samples.enumerated().map { index, sample in
                guard let percent = sample.percents["Weekly"] else { return sample }
                let taken = percent < 4 ? percent : index % 41 == 0 ? min(6, percent - 1) : index % 17 == 0 ? 1 : 0
                guard taken < percent || index % 5 == 0 else { return sample }
                return UsageSample(t: sample.t, percents: ["Weekly": percent - taken], resets: sample.resets)
            }
        },
    ]

    static func rows(_ person: Person) -> [ForecastBaselineTests.Row] {
        let end = OfferWorld.begin.addingTimeInterval(35 * day)
        let each = person.limits.map { $0.samples(until: end) }
        let all = person.recorded(each[0].indices.map { i in
            UsageSample(
                t: each[0][i].t,
                percents: each.reduce(into: [:]) { $0.merge($1[i].percents) { a, _ in a } },
                resets: each.reduce(into: [:]) { $0.merge($1[i].resets ?? [:]) { a, _ in a } })
        })
        var rows: [ForecastBaselineTests.Row] = [], previous: [String: UsagePrediction] = [:]
        var now = OfferWorld.begin.addingTimeInterval(1.4 * day)
        while now < end {
            let have = all.filter { $0.t <= now }
            let meters = person.limits.enumerated().map { $1.meter(have, at: now, rank: $0) }
            let profiles = person.limits.reduce(into: [String: WeeklyProfile]()) {
                $0[$1.label] = WeeklyProfile.build(samples: have, label: $1.label, calendar: person.calendar)
            }
            previous = PredictionEngine.predictAll(
                meters: meters, samples: have, profiles: profiles, previous: previous, now: now)
            rows += previous.keys.sorted().map {
                ForecastBaselineTests.Row(at: now, label: "\(person.name): \($0)", previous[$0]!)
            }
            now = now.addingTimeInterval(37 * hour)
        }
        return rows
    }

    @Test("nobody who never runs out and never had a reset sees another forecast")
    func untouched() throws {
        for person in Self.people {
            for limit in person.limits {
                let highest = limit.samples(until: OfferWorld.begin.addingTimeInterval(35 * Self.day))
                    .compactMap { $0.percents[limit.label] }.max() ?? 0
                #expect(highest < 100, "\(person.name) must never be full")
            }
        }
        try ForecastBaselineTests.compare(Self.people.flatMap(Self.rows), with: "forecast-untouched")
    }
}
