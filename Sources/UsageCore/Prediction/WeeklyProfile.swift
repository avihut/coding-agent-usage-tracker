import Foundation

/// The learned hour-of-week burn rhythm for one meter: how fast this user
/// typically spends the limit at each moment of the week, estimated from the
/// persisted sample history. Feeds `PredictionEngine` as the baseline a burst
/// decays toward, and the activity section's typical-week overlay.
///
/// Buckets are 4-hour blocks × 7 weekdays (42), in the calendar's local time:
/// fine enough to separate "weekday evenings" from "weekend mornings", coarse
/// enough that two weeks of history observes every bucket a few times. Each
/// bucket's rate is shrunk by `priorHours` of pseudo-observation toward a
/// STRUCTURED estimate — this weekday's own rate × this block-of-day's own
/// rate ÷ the global rate, the independence model over the two margins — so a
/// block seen once doesn't overreact, and a weekday or an hour-of-day the
/// person never uses forecasts zero BY CONSTRUCTION.
///
/// It used to shrink toward the flat whole-history mean, and that was wrong in
/// a way that reached the menu bar (v0.99.3): for a Sun–Thu user with five
/// quiet weeks, the prior still weighed 30–40% of a bucket with 12–20 observed
/// hours, so Fri+Sat carried ~10% and every 00:00–08:00 block another ~11% of
/// the modeled week despite ~0% observed — while the busy blocks were pulled
/// down to pay for it. A flattened expectation also inflates
/// `paceFactor`, so a perfectly normal Tuesday read as 1.28× hot and the
/// forecast steepened every remaining day into a false crossing.
public struct WeeklyProfile: Sendable, Equatable {
    public static let blocksPerDay = 6
    public static let bucketCount = 7 * blocksPerDay
    /// History span needed before the profile drives forecasts and charts —
    /// two full weekly cycles, so every hour-of-week was seen twice.
    public static let activationSpan: TimeInterval = 14 * 86400
    /// Pseudo-observation hours pulling each bucket toward its structured
    /// estimate (weekday rate × block rate ÷ global rate), never toward a flat
    /// mean — an unused weekday or hour-of-day must stay at zero.
    public static let priorHours = 8.0
    /// Sample gaps beyond this are dropped: smearing one delta across days
    /// says nothing about hour-of-week structure.
    public static let maximumGap: TimeInterval = 48 * 3600
    /// Additive shrink (percentage points) keeping the pace factor tame
    /// early in a window, when "expected so far" is still near zero.
    public static let paceShrink = 5.0
    /// Clamped tight (v0.99.3): the factor is a nudge on the typical week, not
    /// a re-estimate of it — a 4× ceiling let two hot days quadruple the
    /// remaining five.
    public static let paceFactorRange = 0.5...2.0

    /// Typical %/hour per bucket, weekday-major: Sunday's six blocks first.
    public let rates: [Double]
    /// Actually observed hours per bucket (diagnostics + settings readout).
    public let observedHours: [Double]
    /// Whole-history mean burn in %/hour — the normalizer of the structured
    /// prior. Over the hours observed, so NOT a week's rate: whatever wasn't
    /// seen, or was seen at 100%, counts in it as an average hour
    /// (`typicalWeek`).
    public let globalRatePerHour: Double
    /// How much time the samples actually WATCHED: the sum of the gaps
    /// between consecutive samples, holes longer than `maximumGap` left out.
    /// Not oldest-to-newest (0.101.0, user-reported): a harness sampled for
    /// a day in August and a day in September spanned five weeks, read as
    /// "ready", and a rhythm learned from almost nothing replaced a forecast
    /// that had correctly seen the limit running out. A continuously running
    /// install measures the same either way.
    public let historySpan: TimeInterval
    /// Consecutive-sample pairs that survived the filters.
    public let pairCount: Int
    /// Weekdays (Sunday 0) and blocks of the day only ever seen at 100%:
    /// nobody knows what they use, and `rates` holds an average instead.
    public internal(set) var guessedDays: Set<Int> = [], guessedBlocks: Set<Int> = []
    let calendar: Calendar

    public var isReady: Bool { historySpan >= Self.activationSpan }
    public var remainingUntilReady: TimeInterval {
        max(0, Self.activationSpan - historySpan)
    }

    /// Builds the profile from the sample history, or nil when the history
    /// doesn't hold two readings of this meter yet.
    ///
    /// Consumption is measured between consecutive samples and attributed
    /// uniformly across the blocks the pair spans — a delta of zero across a
    /// quiet night correctly teaches those blocks a low rate. Pairs are
    /// dropped when the percent fell or the reported reset moved beyond
    /// `ResetStamp` jitter (the window rolled over between reads, so the
    /// delta doesn't describe consumption) and when the gap exceeds
    /// `maximumGap`.
    ///
    /// Each bucket is then shrunk toward its STRUCTURED estimate rather than
    /// toward the flat global mean. With `d` the weekday and `b` the
    /// block-of-day:
    ///
    ///     dayRate[d]   = Σ gained over that weekday's 6 buckets ÷ Σ hours
    ///     blockRate[b] = Σ gained over that block across the 7 weekdays ÷ Σ hours
    ///     global       = Σ gained ÷ Σ hours
    ///     structured   = dayRate[d] × blockRate[b] ÷ global   (0 when global is 0)
    ///     rate         = (gained + priorHours × structured) ÷ (hours + priorHours)
    ///
    /// The multiplicative form is the independence model: a bucket with thin
    /// coverage is guessed from "how busy is this weekday" × "how busy is this
    /// hour-of-day", so a never-used Saturday and a never-used 04:00 both
    /// carry a zero factor and the bucket forecasts zero no matter how little
    /// it was observed. A margin with no observed hours at all counts as zero
    /// too — past `activationSpan` every weekday and block has been seen, so
    /// that only ever concerns a profile too young to drive a forecast.
    ///
    /// HOURS AT 100% are unknown, not quiet: nothing could be used then,
    /// whatever the person wanted. They teach no rate, but still count as
    /// watched. A weekday or block-of-day seen ONLY at 100% counts as an
    /// average one instead of zero; one not seen for any other reason (the Mac
    /// was off) stays at zero. That average is a guess, so the profile says
    /// which ones they are (`guessedDays`, `guessedBlocks`).
    ///
    /// `excluding` are the spans that say nothing about a typical week — the
    /// vendor's promotions (`PromotionDates`), when the same work moves the
    /// meter by less. They count neither as spending nor as watched time.
    public static func build(
        samples: [UsageSample], label: String, excluding: [DateInterval] = [],
        calendar: Calendar = .current
    ) -> WeeklyProfile? {
        let points = samples
            .compactMap { sample in
                sample.percents[label].map {
                    (t: sample.t, percent: $0, reset: sample.resets?[label])
                }
            }
            .sorted { $0.t < $1.t }
        guard points.count >= 2 else { return nil }

        var gainedByBucket = [Double](repeating: 0, count: bucketCount)
        var hoursByBucket = [Double](repeating: 0, count: bucketCount)
        var fullDays = Set<Int>(), fullBlocks = Set<Int>()
        var pairs = 0
        var watched: TimeInterval = 0
        for (a, b) in zip(points, points.dropFirst()) {
            let dt = b.t.timeIntervalSince(a.t)
            guard dt > 0, dt <= maximumGap,
                  !excluding.contains(where: { a.t < $0.end && b.t > $0.start })
            else { continue }
            // Watched time counts even where the pair teaches no rate (a
            // reset, a correction): the span is about coverage.
            watched += dt
            guard b.percent >= a.percent else { continue }
            if let resetA = a.reset, let resetB = b.reset,
               ResetStamp.moved(resetA, resetB) { continue }
            let full = a.percent >= 100
            let gained = Double(b.percent - a.percent)
            if !full { pairs += 1 }
            var cursor = a.t
            while cursor < b.t {
                let sliceEnd = min(blockEnd(after: cursor, calendar: calendar), b.t)
                let slice = sliceEnd.timeIntervalSince(cursor)
                let index = bucketIndex(for: cursor, calendar: calendar)
                cursor = sliceEnd
                if full {
                    fullDays.insert(index / blocksPerDay)
                    fullBlocks.insert(index % blocksPerDay)
                    continue
                }
                hoursByBucket[index] += slice / 3600
                gainedByBucket[index] += gained * (slice / dt)
            }
        }

        let totalHours = hoursByBucket.reduce(0, +)
        guard totalHours > 0 else { return nil }
        let global = gainedByBucket.reduce(0, +) / totalHours

        // The two margins of the 7 × 6 table, each a plain rate over its own
        // observed hours; a margin nobody burned in (or nobody was observed
        // in) is zero, which is what carries a never-used weekday or
        // hour-of-day through the prior as an exact zero.
        var dayGained = [Double](repeating: 0, count: 7)
        var dayHours = [Double](repeating: 0, count: 7)
        var blockGained = [Double](repeating: 0, count: blocksPerDay)
        var blockHours = [Double](repeating: 0, count: blocksPerDay)
        for index in 0..<bucketCount {
            dayGained[index / blocksPerDay] += gainedByBucket[index]
            dayHours[index / blocksPerDay] += hoursByBucket[index]
            blockGained[index % blocksPerDay] += gainedByBucket[index]
            blockHours[index % blocksPerDay] += hoursByBucket[index]
        }
        let guessedDays = fullDays.filter { dayHours[$0] == 0 }
        let guessedBlocks = fullBlocks.filter { blockHours[$0] == 0 }
        let dayRate = (0..<7).map {
            dayHours[$0] > 0 ? dayGained[$0] / dayHours[$0] : guessedDays.contains($0) ? global : 0
        }
        let blockRate = (0..<blocksPerDay).map {
            blockHours[$0] > 0 ? blockGained[$0] / blockHours[$0] : guessedBlocks.contains($0) ? global : 0
        }

        let rates = (0..<bucketCount).map { index -> Double in
            let structured = global > 0
                ? dayRate[index / blocksPerDay] * blockRate[index % blocksPerDay] / global
                : 0
            return (gainedByBucket[index] + priorHours * structured)
                / (hoursByBucket[index] + priorHours)
        }
        return WeeklyProfile(
            rates: rates, observedHours: hoursByBucket, globalRatePerHour: global,
            historySpan: watched, pairCount: pairs,
            guessedDays: guessedDays, guessedBlocks: guessedBlocks,
            calendar: calendar)
    }

    /// What a typical week uses, in percent of the limit: every bucket for
    /// its four hours. Past 100 for someone who runs out. A figure to show
    /// only when nothing in it `isGuessed`.
    public var typicalWeek: Double { rates.reduce(0, +) * 24 / Double(Self.blocksPerDay) }

    /// The part of `typicalWeek` that was really seen.
    public var measuredWeek: Double {
        rates.indices.reduce(0.0) { isGuess($1) ? $0 : $0 + rates[$1] } * 24 / Double(Self.blocksPerDay)
    }

    /// Whether any weekday or block of the day is a guess. Good enough to
    /// forecast with, never to be shown as something measured.
    public var isGuessed: Bool { !guessedDays.isEmpty || !guessedBlocks.isEmpty }

    /// Whether this bucket's rate is a guess.
    public func isGuess(_ index: Int) -> Bool {
        guessedDays.contains(index / Self.blocksPerDay) || guessedBlocks.contains(index % Self.blocksPerDay)
    }

    /// The weekdays (Sunday 0) that use the most and the least, among those
    /// really seen; nil when fewer than two were.
    public var busiestAndQuietestDay: (busiest: Int, quietest: Int)? {
        let shares = weekdayShares(), seen = (0..<7).filter { !guessedDays.contains($0) }
        guard seen.count > 1,
              let busiest = seen.max(by: { shares[$0] < shares[$1] }),
              let quietest = seen.min(by: { shares[$0] < shares[$1] })
        else { return nil }
        return (busiest, quietest)
    }

    /// The typical rate at an instant, %/hour.
    public func rate(at date: Date) -> Double {
        rates[Self.bucketIndex(for: date, calendar: calendar)]
    }

    /// Expected percent gained across a span at the typical rhythm — the
    /// baseline integral behind profile-based forecasts.
    public func expectedPercent(from start: Date, to end: Date) -> Double {
        guard end > start else { return 0 }
        var total = 0.0
        var cursor = start
        while cursor < end {
            let sliceEnd = min(Self.blockEnd(after: cursor, calendar: calendar), end)
            total += rate(at: cursor) * sliceEnd.timeIntervalSince(cursor) / 3600
            cursor = sliceEnd
        }
        return total
    }

    /// How this window compares to the typical one so far: >1 running hot,
    /// <1 running cool. Additively shrunk so a freshly reset window doesn't
    /// divide near-zero by near-zero, and clamped to stay sane. Hours inside
    /// an offer are expected to cost their share. What a reset inside the
    /// window `wiped` was used too, and the hours the limit was full before
    /// it are expected to have cost nothing.
    public func paceFactor(
        percent: Int, windowStart: Date, offers: OfferPace = .none, wiped: WipedUse = .none, now: Date
    ) -> Double {
        let expected = PredictionEngine.availableSpans(from: windowStart, to: now, lockouts: wiped.full)
            .flatMap { offers.pieces(from: $0.start, to: $0.end) }
            .reduce(0) { $0 + $1.share * expectedPercent(from: $1.start, to: $1.end) }
        let raw = (Double(percent + wiped.points) + Self.paceShrink) / (expected + Self.paceShrink)
        return min(max(raw, Self.paceFactorRange.lowerBound), Self.paceFactorRange.upperBound)
    }

    /// Each weekday's share of a typical week's burn (Sunday-first, sums to
    /// 1) — the shape the activity chart stretches over its 7-day bars.
    /// Uniform when the history hasn't seen any burn at all.
    public func weekdayShares() -> [Double] {
        let daily = (0..<7).map { day in
            rates[day * Self.blocksPerDay..<(day + 1) * Self.blocksPerDay].reduce(0, +)
        }
        let total = daily.reduce(0, +)
        guard total > 0 else { return Array(repeating: 1.0 / 7, count: 7) }
        return daily.map { $0 / total }
    }

    /// Absolute weekday-major bucket: (Foundation weekday − 1) × 6 + hour÷4.
    /// Sunday is index 0 regardless of the calendar's first-weekday setting,
    /// so stored profiles and chart columns can never disagree on alignment.
    public static func bucketIndex(for date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.weekday, .hour], from: date)
        let day = (((components.weekday ?? 1) - 1) % 7 + 7) % 7
        let block = min(blocksPerDay - 1, max(0, (components.hour ?? 0) / 4))
        return day * blocksPerDay + block
    }

    /// The end of the 4-hour block containing `date` — calendar-correct
    /// across DST shifts, and guaranteed to advance past `date` so the
    /// attribution walk always terminates.
    static func blockEnd(after date: Date, calendar: Calendar) -> Date {
        var components = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        components.hour = ((components.hour ?? 0) / 4) * 4
        let blockStart = calendar.date(from: components) ?? date
        let end = calendar.date(byAdding: .hour, value: 4, to: blockStart)
            ?? date.addingTimeInterval(4 * 3600)
        return end > date ? end : date.addingTimeInterval(4 * 3600)
    }
}
