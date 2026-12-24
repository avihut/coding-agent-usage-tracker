import Foundation

@testable import UsageCore

/// An INVENTED person for the forecast tests: a made-up working week, one
/// limit it fills, the tokens that filled it, and an offer that makes the
/// same work count for less. Nobody's real usage.
struct OfferWorld {
    static let hour: TimeInterval = 3600, day: TimeInterval = 86400, week: TimeInterval = 7 * 86400
    /// Seven weeks before the offer; a Monday, midnight.
    static let begin = DigestQueryTests.iso("2027-01-11T00:00:00Z")
    static let offer = DateInterval(start: DigestQueryTests.iso("2027-03-01T10:00:00Z"), duration: 14 * day)
    static let model = "test-model"
    static let pricing = PricingTable(
        rates: [model: ModelRates(input: 0.001, output: 0.001)], fetchedAt: begin, source: .live)
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    var label = "Weekly"
    /// How often the meter is read.
    var step: TimeInterval = 1800
    var window = week
    /// Points an ordinary working hour costs; 61 such hours make a week.
    var pointsPerHour = 1.3
    /// When the windows turn over.
    var anchor = DigestQueryTests.iso("2027-01-13T18:00:00Z")
    /// What the vendor's label says, and what the offer really does here.
    var multiplier: Double? = 2
    var price = 0.5
    /// How much this person works, 1 being their usual.
    var work: @Sendable (Date) -> Double = { _ in 1 }
    /// The vendor's one-time reset: the meter falls to 0 inside its window.
    var resetUsedAt: Date?

    /// Busy weekdays, quieter evenings, a little at the weekend.
    static func rhythm(_ t: Date) -> Double {
        let seconds = t.timeIntervalSince(begin)
        let hour = Int(seconds / 3600) % 24, weekend = Int(seconds / day) % 7 >= 5
        if weekend { return (11..<18).contains(hour) ? 0.35 : 0 }
        return (9..<19).contains(hour) ? 1 : (19..<23).contains(hour) ? 0.3 : 0
    }

    /// Points the work of one step would cost without any offer.
    private func ordinary(_ t: Date) -> Double { Self.rhythm(t) * pointsPerHour * work(t) * step / 3600 }
    private func gained(_ t: Date) -> Double { ordinary(t) * (Self.offer.contains(t) ? price : 1) }

    func windowStart(_ t: Date) -> Date {
        anchor.addingTimeInterval((t.timeIntervalSince(anchor) / window).rounded(.down) * window)
    }

    func samples(until end: Date) -> [UsageSample] {
        var out: [UsageSample] = [], used = 0.0, t = Self.begin, start = windowStart(t)
        while t <= end {
            if windowStart(t) != start { start = windowStart(t); used = 0 }
            if let reset = resetUsedAt, t >= reset, t.addingTimeInterval(-step) < reset { used = 0 }
            out.append(UsageSample(
                t: t, percents: [label: min(100, Int(used + 1e-9))],
                resets: [label: start.addingTimeInterval(window)]))
            used += gained(t)
            t = t.addingTimeInterval(step)
        }
        return out
    }

    /// 1,000 tokens, a dollar, for every ordinary point of work.
    func timeline(until end: Date) -> [TokenSlot] {
        stride(from: 0, to: end.timeIntervalSince(Self.begin), by: step).compactMap {
            let t = Self.begin.addingTimeInterval($0), tokens = Int((ordinary(t) * 1000).rounded())
            return tokens > 0 ? TokenSlot(t: t, model: Self.model, tally: TokenTally(input: tokens, output: 0)) : nil
        }
    }

    func meter(_ samples: [UsageSample], at now: Date, rank: Int = 1) -> Meter {
        Meter(
            id: label, label: label, percent: samples.last?.percents[label],
            resetsAt: windowStart(now).addingTimeInterval(window), level: .normal, rank: rank,
            limitWindow: window)
    }

    /// Where the window really ends, were there no limit at 100.
    func truth(_ samples: [UsageSample], at now: Date) -> Double {
        let left = windowStart(now).addingTimeInterval(window).timeIntervalSince(now)
        return Double(samples.last?.percents[label] ?? 0)
            + stride(from: 0, to: left, by: step).reduce(0) { $0 + gained(now.addingTimeInterval($1)) }
    }
}
