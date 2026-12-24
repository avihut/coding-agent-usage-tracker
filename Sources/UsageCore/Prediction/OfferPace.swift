import Foundation

/// A vendor's offer as the forecast sees it: when it runs, and the most it can
/// slow a meter (2: the same work counts half). Nil when the vendor gave no
/// usable number; the forecast then stays what it would be without an offer.
public struct OfferSpan: Sendable, Equatable {
    public let interval: DateInterval
    public let multiplier: Double?

    public init(interval: DateInterval, multiplier: Double?) {
        self.interval = interval
        self.multiplier = multiplier
    }
}

/// How far an hour of ordinary work moves ONE meter: 1 outside an offer, a
/// share of that inside one. `none` is the ordinary case, and arithmetic with
/// it is exactly the arithmetic without offers.
///
/// The offer's own number is only the MOST it can explain. How much of it is
/// real is measured, per meter, because an offer may not touch every limit
/// and because people change their habits with it:
///
///     by the meter = (points gained in the offer + 5) ÷ (points the learned week expected + 5)
///     by tokens    = (points gained in the offer + 5) ÷ (what its tokens cost outside offers + 5)
///     share        = the larger of the two, within 1/multiplier ... 1
///
/// The meter alone reads a quiet holiday as an offer; tokens tell the two
/// apart. Tokens alone would forecast a calm week for someone who works twice
/// as much because of the offer; the meter sees that. Taking the larger errs
/// toward the forecast without an offer: a false calm is worse than a false
/// warning. (docs/MEASUREMENT.md, Promotions and the forecast)
public struct OfferPace: Sendable, Equatable {
    struct Share: Sendable, Equatable {
        let interval: DateInterval
        let value: Double
    }

    /// Sorted by start.
    let shares: [Share]

    public static let none = OfferPace(shares: [])
    public var isNone: Bool { shares.isEmpty }

    init(shares: [Share]) {
        self.shares = shares.sorted { $0.interval.start < $1.interval.start }
    }

    // MARK: - Using it

    func share(at t: Date) -> Double {
        shares.first { $0.interval.start <= t && t < $0.interval.end }?.value ?? 1
    }

    /// `start...end` cut where the share changes.
    func pieces(from start: Date, to end: Date) -> [(start: Date, end: Date, share: Double)] {
        guard end > start else { return [] }
        var pieces: [(start: Date, end: Date, share: Double)] = []
        var cursor = start
        for share in shares where share.interval.end > cursor && share.interval.start < end {
            let from = max(share.interval.start, cursor), to = min(share.interval.end, end)
            if from > cursor { pieces.append((cursor, from, 1)) }
            pieces.append((from, to, share.value))
            cursor = to
        }
        if cursor < end { pieces.append((cursor, end, 1)) }
        return pieces
    }

    // MARK: - Measuring it

    /// Points of doubt: how much a meter must show before it is believed.
    /// The pace factor's own shrink, for the same reason.
    static let doubt = WeeklyProfile.paceShrink
    /// This long without a gain is time away. It says nothing about the
    /// offer, and counted as expected it would read as a strong one.
    static let awayAfter: TimeInterval = 86400
    /// What tokens usually cost is read off the four weeks before the offer.
    /// Further back is another mix of models, and may be thin: tokens of
    /// transcripts deleted before the app kept them are gone.
    static let priceMemory: TimeInterval = 28 * 86400

    /// The pace of every meter an offer may be slowing; a meter that isn't
    /// listed is forecast as if there were no offer.
    public static func measure(
        meters: [Meter], offers: [OfferSpan], samples: [UsageSample],
        profiles: [String: WeeklyProfile], timeline: [TokenSlot], pricing: PricingTable, now: Date
    ) -> [String: OfferPace] {
        var paces: [String: OfferPace] = [:]
        // Limits that count the same models share one walk over the tokens.
        var spendings: [[String]?: TokenSpending] = [:]
        // Nothing before this is asked about, whichever offers a meter's
        // window touches: most of what is on record can stay unread.
        let begun = offers.filter { ($0.multiplier ?? 1) > 1 && $0.interval.start <= now }
        guard let first = begun.map(\.interval.start).min() else { return [:] }
        let horizon = first.addingTimeInterval(-priceMemory)
        let samples = samples.filter { $0.t >= horizon }
        let timeline = timeline.filter { $0.t >= horizon }
        for meter in meters {
            guard let reset = meter.resetsAt, reset > now, let window = meter.limitWindow,
                  let profile = profiles[meter.label], profile.isReady
            else { continue }
            // The recent rate may look back past the window's start.
            let since = min(reset.addingTimeInterval(-window), now.addingTimeInterval(-meter.rateWindow))
            let running = begun.filter { $0.interval.end > since }
            guard !running.isEmpty else { continue }
            let scope = meter.countedScope
            let spending = spendings[scope]
                ?? TokenSpending(timeline: timeline, pricing: pricing, scope: scope)
            spendings[scope] = spending
            let steps = OfferSteps(samples: samples, label: meter.label, spending: spending)
            let shares = running.compactMap { offer -> Share? in
                guard let price = steps.pointsPerDollar(
                    before: offer.interval, outside: offers.map(\.interval))
                else { return nil }
                let seen = steps.seen(in: offer.interval, profile: profile)
                let byMeter = (seen.gained + doubt) / (seen.expected + doubt)
                let byTokens = (seen.pricedGained + doubt) / (seen.dollars * price + doubt)
                let value = max(1 / (offer.multiplier ?? 1), byMeter, byTokens)
                return value < 1 ? Share(interval: offer.interval, value: value) : nil
            }
            if !shares.isEmpty { paces[meter.label] = OfferPace(shares: shares) }
        }
        return paces
    }
}

/// One meter's record as steps between consecutive readings, each with the
/// dollars its tokens list for. Gains are the RISES: a vendor's reset inside
/// a window drops the meter without taking back what was used.
private struct OfferSteps {
    struct Step {
        let start: Date
        let end: Date
        let gained: Double
        /// Nil when some of its tokens have no price: unknown, not free.
        let dollars: Double?
    }

    let steps: [Step]
    /// Before the first token on record a gain can't be priced.
    let pricedSince: Date?

    init(samples: [UsageSample], label: String, spending: TokenSpending) {
        let readings = samples
            .compactMap { sample in
                sample.percents[label].map {
                    (t: sample.t, percent: $0, reset: sample.resets?[label], spent: spending.total(until: sample.t))
                }
            }
            .sorted { $0.t < $1.t }
        steps = zip(readings, readings.dropFirst()).compactMap { a, b in
            let gap = b.t.timeIntervalSince(a.t)
            guard gap > 0, gap <= WeeklyProfile.maximumGap, b.percent >= a.percent, a.percent < 100
            else { return nil }
            if let resetA = a.reset, let resetB = b.reset, ResetStamp.moved(resetA, resetB) { return nil }
            return Step(
                start: a.t, end: b.t, gained: Double(b.percent - a.percent),
                dollars: a.spent.unpriced == b.spent.unpriced ? b.spent.dollars - a.spent.dollars : nil)
        }
        pricedSince = spending.firstSpent
    }

    /// What a dollar of tokens moved this meter in the weeks before `offer`,
    /// any other offer's days left out. Nil without enough on record to say.
    func pointsPerDollar(before offer: DateInterval, outside offers: [DateInterval]) -> Double? {
        guard let pricedSince else { return nil }
        let since = max(pricedSince, offer.start.addingTimeInterval(-OfferPace.priceMemory))
        var gained = 0.0, dollars = 0.0
        for step in steps where step.start >= since && step.end <= offer.start {
            guard let spent = step.dollars,
                  !offers.contains(where: { step.start < $0.end && step.end > $0.start })
            else { continue }
            gained += step.gained
            dollars += spent
        }
        return gained >= OfferPace.doubt && dollars > 0 ? gained / dollars : nil
    }

    func seen(
        in offer: DateInterval, profile: WeeklyProfile
    ) -> (gained: Double, expected: Double, pricedGained: Double, dollars: Double) {
        var gained = 0.0, expected = 0.0, pricedGained = 0.0, dollars = 0.0
        // Steps that follow each other are asked about as one stretch: the
        // rhythm is walked block by block, too slow to ask per reading.
        var waiting = 0.0
        var stretch: (start: Date, end: Date)?
        var lastGain: Date?
        func close() {
            if let open = stretch { waiting += profile.expectedPercent(from: open.start, to: open.end) }
            stretch = nil
        }
        func settle(at t: Date) {
            close()
            if t.timeIntervalSince(lastGain ?? t) <= OfferPace.awayAfter { expected += waiting }
            waiting = 0
            lastGain = t
        }
        for step in steps where step.start >= offer.start && step.end <= offer.end {
            lastGain = lastGain ?? step.start
            if let open = stretch, open.end == step.start {
                stretch = (open.start, step.end)
            } else {
                close()
                stretch = (step.start, step.end)
            }
            if let spent = step.dollars {
                pricedGained += step.gained
                dollars += spent
            }
            if step.gained > 0 {
                gained += step.gained
                settle(at: step.end)
            }
        }
        if let end = stretch?.end { settle(at: end) }
        return (gained, expected, pricedGained, dollars)
    }
}

/// Running totals of the tokens a meter counts, at list prices.
private struct TokenSpending {
    typealias Total = (dollars: Double, unpriced: Int)

    private var times: [Date] = []
    private var totals: [Total] = [(0, 0)]
    var firstSpent: Date? { times.first }

    init(timeline: [TokenSlot], pricing: PricingTable, scope: [String]?) {
        var known: [String: (counts: Bool, rates: ModelRates?)] = [:]
        for slot in timeline.sorted(by: { $0.t < $1.t }) where slot.tally.total > 0 {
            let model: (counts: Bool, rates: ModelRates?)
            if let seen = known[slot.model] {
                model = seen
            } else {
                model = (Meter.inScope(slot.model, needles: scope), pricing.rates(for: slot.model))
                known[slot.model] = model
            }
            guard model.counts else { continue }
            var total = totals[totals.count - 1]
            if let rates = model.rates {
                total.dollars += rates.dollars(for: slot.tally)
            } else {
                total.unpriced += slot.tally.total
            }
            times.append(slot.t)
            totals.append(total)
        }
    }

    func total(until t: Date) -> Total {
        var low = 0, high = times.count
        while low < high {
            let middle = (low + high) / 2
            if times[middle] < t { low = middle + 1 } else { high = middle }
        }
        return totals[low]
    }
}
