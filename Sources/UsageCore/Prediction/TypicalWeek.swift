import Foundation

/// What the pictures may show of the learned week. A weekday or time of day
/// only ever seen at 100% is a guess (`isGuess`): the forecast uses it, the
/// typical-week line and the rhythm's squares never show it as learned.
extension WeeklyProfile {
    /// The typical-week line over a shown week's bars, one height per bar in
    /// the bars' own unit. Nil for a guessed day; nil altogether when there is
    /// no line to draw (`hasTypicalLine`), or nothing to stretch it over.
    ///
    /// The days it shows share out the total of THEIR bars: work done on a
    /// guessed day doesn't lift the others. A guessed time of day is left out
    /// of every day's share.
    public func typicalLine(over bars: [(weekday: Int, value: Double)]) -> [Double?]? {
        guard hasTypicalLine else { return nil }
        let shown = bars.filter { !guessedDays.contains($0.weekday) }
        let total = shown.reduce(0) { $0 + $1.value }
        guard total > 0 else { return nil }
        let daily = (0..<7).map { day in
            Self.buckets(of: day).reduce(0.0) { isGuess($1) ? $0 : $0 + rates[$1] }
        }
        let week = daily.reduce(0, +)
        return bars.map { bar in
            guard !guessedDays.contains(bar.weekday) else { return nil }
            // No burn seen at all: an even week, like `weekdayShares`.
            return (week > 0 ? daily[bar.weekday] / week : 1 / Double(7 - guessedDays.count)) * total
        }
    }

    /// Whether the week can be drawn as a line. With a guess in it that takes
    /// two days really watched below 100%: a day the Mac was always off is
    /// not a guess, but it is no second day either.
    public var hasTypicalLine: Bool {
        !isGuessed || (0..<7).count { day in Self.buckets(of: day).contains { observedHours[$0] > 0 } } > 1
    }

    /// How strong a rhythm square is, 0 to 1 of the busiest hour really seen;
    /// nil for a guess.
    public func squareStrength(_ index: Int) -> Double? {
        guard !isGuess(index) else { return nil }
        let peak = rates.indices.reduce(0.0) { isGuess($1) ? $0 : max($0, rates[$1]) }
        return peak > 0 ? rates[index] / peak : 0
    }

    /// Two weeks watched without one reading below 100%. There is no profile
    /// then, and no countdown to one would be true. Without a limit to look at
    /// (the first launch) nothing was watched. Asked on every draw: it stops at
    /// the first reading below 100%, and walking a whole history that has none
    /// is 0.4 ms.
    public static func onlyEverFull(samples: [UsageSample], label: String?) -> Bool {
        guard let label else { return false }
        var watched: TimeInterval = 0, last: Date?
        for sample in samples {
            guard let percent = sample.percents[label] else { continue }
            guard percent >= 100 else { return false }
            if let last, case let gap = sample.t.timeIntervalSince(last), gap > 0, gap <= maximumGap { watched += gap }
            last = sample.t
        }
        return watched >= activationSpan
    }

    private static func buckets(of day: Int) -> Range<Int> {
        day * blocksPerDay..<(day + 1) * blocksPerDay
    }
}

extension [Meter] {
    /// The limit whose rhythm the typical week is: the overall weekly one, or
    /// the first longer limit there is.
    public var overallWeekly: Meter? { first { $0.rank == 1 } ?? first { $0.rank > 0 } }
}
