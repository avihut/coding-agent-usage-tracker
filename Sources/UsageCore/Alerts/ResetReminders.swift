import Foundation

/// WHEN a saved reset is said to end soon. One rule for the macOS alert and
/// the panel's notice, so the two can't speak at different times.
enum ResetReminders {
    /// Hours before the end. Three days survives a weekend with the Mac off;
    /// three hours is still time to use it (user-directed 2026-12-25).
    static let steps = [72, 24, 3]
    /// Nobody is told at night: such a reminder comes the evening BEFORE,
    /// because after the night there may be nothing left to say.
    static let nightStarts = 22
    static let nightEnds = 8
    static let evening = 21
    /// "Available" already said when the reset ends. A reminder this soon
    /// after it says nothing new, except the last one.
    static let quietAfterTelling: TimeInterval = 12 * 3600

    struct Reminder: Sendable, Equatable {
        let step: Int
        let at: Date
    }

    /// The reminders for a reset first seen at `seenAt`, in order. `wasTold`:
    /// the person heard of it then, end included.
    static func times(
        seenAt: Date, wasTold: Bool, endsAt: Date, calendar: Calendar
    ) -> [Reminder] {
        steps.compactMap { step in
            let own = endsAt.addingTimeInterval(-Double(step) * 3600)
            guard own > seenAt else { return nil }
            var at = beforeNight(own, calendar: calendar)
            // That evening is over already: its own time, night or not.
            if at <= seenAt { at = own }
            if wasTold, step != steps.last, at.timeIntervalSince(seenAt) < quietAfterTelling { return nil }
            return Reminder(step: step, at: at)
        }
    }

    private static func beforeNight(_ date: Date, calendar: Calendar) -> Date {
        let hour = calendar.component(.hour, from: date)
        guard hour >= nightStarts || hour < nightEnds else { return date }
        let day = hour >= nightStarts
            ? date : calendar.date(byAdding: .day, value: -1, to: date) ?? date
        return calendar.date(bySettingHour: evening, minute: 0, second: 0, of: day) ?? date
    }
}
