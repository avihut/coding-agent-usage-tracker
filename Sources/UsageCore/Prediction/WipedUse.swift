import Foundation

/// What resets INSIDE a running limit window took off its meter. A vendor can
/// zero a meter while its window runs on; what was used before that still says
/// how this window is going, and the meter no longer shows it.
public struct WipedUse: Sendable, Equatable {
    /// Points the meter showed before each reset, added up.
    var points = 0
    /// Stretches the limit was full before a reset: nothing could be used
    /// then, so nothing was expected either. In order, never overlapping.
    var full: [DateInterval] = []

    public static let none = WipedUse()

    /// A smaller fall teaches too little to tell it from a correction.
    static let smallestFall = 5
    /// A 0 whose old level is back this soon was a wrong reading.
    static let takenBackWithin: TimeInterval = 3600

    /// The resets of `label` in the window ending at `reset`, by the rule the
    /// charts and the reset notice use (`ResetCliffs`): the meter fell to 0
    /// under an unmoved reset stamp. Readings with another stamp are another
    /// window's and say nothing about this one: the poll on the boundary still
    /// reads the old window, and a window that began early has its own.
    static func inside(
        window: DateInterval, samples: [UsageSample], label: String, now: Date
    ) -> WipedUse {
        // A no costs one pass, without copying the record.
        guard fellToZero(in: window, samples: samples, label: label, now: now) else { return .none }
        // Filled BEFORE cutting: the poll right after a reset reports no
        // stamp, and the one to carry can lie before the window's start.
        let readings = ResetCarry.fill(samples).compactMap { sample in
            percent(of: label, in: window, sample, until: now).map {
                ResetCliffs.Sample(t: sample.t, percent: $0, resetsAt: sample.resets?[label])
            }
        }
        var wiped = WipedUse()
        guard var last = readings.first else { return wiped }
        var fullSince = last.percent >= 100 ? last.t : nil
        for (index, reading) in readings.enumerated().dropFirst() {
            if last.percent - reading.percent >= smallestFall,
               ResetCliffs.resetKind(from: last, to: reading) == .midWindow {
                let backBy = reading.t.addingTimeInterval(takenBackWithin)
                if readings[index...].prefix(while: { $0.t <= backBy })
                    .contains(where: { $0.percent >= last.percent }) { continue }
                wiped.points += last.percent
                // To the first 0 seen: when the reset came is not known, and
                // up to there nothing was used.
                if let fullSince { wiped.full.append(DateInterval(start: fullSince, end: reading.t)) }
            }
            // A 100 corrected to 99 wasn't full after all.
            fullSince = reading.percent >= 100 ? fullSince ?? reading.t : nil
            last = reading
        }
        return wiped
    }

    /// Whether any reading of this window fell to 0 at all.
    private static func fellToZero(
        in window: DateInterval, samples: [UsageSample], label: String, now: Date
    ) -> Bool {
        var last = 0
        for sample in samples {
            guard let percent = percent(of: label, in: window, sample, until: now) else { continue }
            if percent == 0, last >= smallestFall { return true }
            last = percent
        }
        return false
    }

    /// What `sample` read of this very window; nil outside it, or with the
    /// reset stamp of another.
    private static func percent(
        of label: String, in window: DateInterval, _ sample: UsageSample, until now: Date
    ) -> Int? {
        guard sample.t >= window.start, sample.t <= now, let percent = sample.percents[label] else { return nil }
        if let stamp = sample.resets?[label], ResetStamp.moved(stamp, window.end) { return nil }
        return percent
    }
}
