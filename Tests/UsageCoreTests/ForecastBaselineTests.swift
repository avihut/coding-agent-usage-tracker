import Foundation
import Testing

@testable import UsageCore

/// The forecasts of an invented account WITHOUT any offer, saved from the
/// engine as it was before it knew about offers (f2eee85). An offer may only
/// ever change a forecast while one runs, so these must not move. (Once they
/// did, on purpose: "Weekly" runs out in some weeks, and since then hours at
/// 100% teach it nothing.)
///
/// `UPDATE_FORECAST_BASELINE=forecast-no-offer` rewrites the file: only for a
/// change that is MEANT to move ordinary forecasts.
@Suite("Forecast: no offer, no change")
struct ForecastBaselineTests {
    struct Row: Codable {
        let at: Date
        let label: String
        let ratePerHour: Double
        let baselineRatePerHour: Double?
        let paceFactor: Double?
        let basis: String
        let projectedAtReset: Int?
        let projectedUnclamped: Double?
        let exhaustsAt: Date?
        let verdict: String
        let rawVerdict: String
        let severity: Double
        let text: String
        let curveCount: Int
        /// Every eighth point of the curve.
        let curve: [Double]

        init(at: Date, label: String, _ made: UsagePrediction) {
            self.at = at
            self.label = label
            ratePerHour = made.ratePerHour
            baselineRatePerHour = made.baselineRatePerHour
            paceFactor = made.paceFactor
            basis = "\(made.basis)"
            projectedAtReset = made.projectedAtReset
            projectedUnclamped = made.projectedUnclamped
            exhaustsAt = made.exhaustsAt
            verdict = "\(made.verdict)"
            rawVerdict = "\(made.rawVerdict)"
            severity = made.severity
            text = made.text
            curveCount = made.curve.count
            curve = made.curve.enumerated().filter { $0.offset % 8 == 0 }.map(\.element.percent)
        }

        var numbers: [Double?] {
            [ratePerHour, baselineRatePerHour, paceFactor, projectedUnclamped, severity] + curve
        }
        var words: [String] {
            [label, basis, verdict, rawVerdict, text, "\(projectedAtReset ?? -1)", "\(curveCount)"]
        }
    }

    /// Two weeklies and a 5-hour limit that is sometimes spent, over five
    /// weeks of uneven days: young and learned rhythms, lockouts, run-outs.
    static func rows(
        _ predict: ([Meter], [UsageSample], [String: WeeklyProfile], [String: UsagePrediction], Date)
            -> [String: UsagePrediction]
    ) -> [Row] {
        let uneven: @Sendable (Date) -> Double = {
            [1, 1.4, 0.6, 1.8, 1, 0.3, 1.2, 0.9, 2][Int($0.timeIntervalSince(OfferWorld.begin) / OfferWorld.day) % 9]
        }
        let limits = [
            OfferWorld(label: "Session", window: 5 * 3600, pointsPerHour: 17, work: uneven),
            OfferWorld(label: "Weekly", pointsPerHour: 1.4, work: uneven),
            OfferWorld(label: "Scoped", pointsPerHour: 0.6, work: uneven),
        ]
        let end = OfferWorld.begin.addingTimeInterval(35 * OfferWorld.day)
        let each = limits.map { $0.samples(until: end) }
        let all = each[0].indices.map { i in
            UsageSample(
                t: each[0][i].t,
                percents: each.reduce(into: [:]) { $0.merge($1[i].percents) { a, _ in a } },
                resets: each.reduce(into: [:]) { $0.merge($1[i].resets ?? [:]) { a, _ in a } })
        }
        var rows: [Row] = [], previous: [String: UsagePrediction] = [:]
        var now = OfferWorld.begin.addingTimeInterval(2.4 * OfferWorld.day)
        while now < end {
            let have = all.filter { $0.t <= now }
            let meters = limits.enumerated().map { $1.meter(have, at: now, rank: $0) }
            let profiles = limits.reduce(into: [String: WeeklyProfile]()) {
                $0[$1.label] = WeeklyProfile.build(samples: have, label: $1.label, calendar: OfferWorld.calendar)
            }
            let made = predict(meters, have, profiles, previous, now)
            rows += made.keys.sorted().map { Row(at: now, label: $0, made[$0]!) }
            previous = made
            now = now.addingTimeInterval(29 * 3600)
        }
        return rows
    }

    @Test("without an offer every forecast is what it was before offers were known")
    func unchanged() throws {
        let rows = Self.rows { meters, samples, profiles, previous, now in
            PredictionEngine.predictAll(
                meters: meters, samples: samples, profiles: profiles, previous: previous, now: now)
        }
        try Self.compare(rows, with: "forecast-no-offer")
    }

    /// Holds `rows` to a saved file, or rewrites that one file when
    /// `UPDATE_FORECAST_BASELINE` names it.
    static func compare(_ rows: [Row], with fixture: String) throws {
        if ProcessInfo.processInfo.environment["UPDATE_FORECAST_BASELINE"] == fixture {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let lines = try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
            let file = URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "Fixtures/\(fixture).json")
            try Data("[\n\(lines.joined(separator: ",\n"))\n]\n".utf8).write(to: file)
            return
        }
        let saved = try JSONDecoder().decode([Row].self, from: loadFixture(fixture))
        try #require(saved.count == rows.count)
        for (now, then) in zip(rows, saved) {
            #expect(now.at == then.at && now.words == then.words)
            // Another macOS may round `exp` differently in the last place.
            for (a, b) in zip(now.numbers, then.numbers) {
                #expect((a == nil) == (b == nil) && abs((a ?? 0) - (b ?? 0)) < 1e-8, "\(now.at) \(now.label)")
            }
            #expect((now.exhaustsAt == nil) == (then.exhaustsAt == nil))
            #expect(abs((now.exhaustsAt ?? now.at).timeIntervalSince(then.exhaustsAt ?? then.at)) < 2)
        }
    }
}
