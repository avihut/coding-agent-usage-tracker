import Foundation

/// Every word about a saved reset, for the alert and the notice alike. The
/// name and what it does come from its provider. It never says that a reset
/// was USED: one can also go with a lowered plan.
enum ResetWords {
    static func available(_ reset: HeldReset) -> String { "\(subject(reset)) available" }

    static func ending(_ reset: HeldReset) -> String {
        "\(subject(reset)) \(reset.count == 1 ? "ends" : "end") soon"
    }

    /// "Use it until Sunday, Jan 10 at 14:15. It clears your weekly limit."
    static func availableText(
        _ reset: HeldReset, readAt: Date, checkedAt: Date? = nil, moment: (Date) -> String
    ) -> String {
        let isOne = reset.count == 1
        let until = reset.endsAt.map { "Use \(isOne ? "it" : "them") until \(moment($0))." }
            ?? "When \(isOne ? "it ends" : "they end") isn't known, so no reminder comes."
        return "\(until) \(rest(reset, readAt: readAt, checkedAt: checkedAt, moment: moment) ?? "")"
            .trimmingCharacters(in: .whitespaces)
    }

    /// "It's gone after Sunday, Jan 10 at 14:15. It clears your weekly limit."
    static func endingText(
        _ reset: HeldReset, endsAt: Date, readAt: Date, checkedAt: Date? = nil, moment: (Date) -> String
    ) -> String {
        "\(reset.count == 1 ? "It's" : "They're") gone after \(moment(endsAt)). \(rest(reset, readAt: readAt, checkedAt: checkedAt, moment: moment) ?? "")"
            .trimmingCharacters(in: .whitespaces)
    }

    /// The one thing worth knowing beside the end, because a banner has four
    /// lines: that it can't be used yet, else that the answer is old by the
    /// time it is read, else what the reset does.
    private static func rest(
        _ reset: HeldReset, readAt: Date, checkedAt: Date?, moment: (Date) -> String
    ) -> String? {
        let isOne = reset.count == 1
        let it = isOne ? "It" : "They"
        let old = checkedAt.flatMap { readAt.timeIntervalSince($0) > SavedResetsStatus.patience ? moment($0) : nil }
        switch SavedReset.Availability(rawValue: reset.availability) {
        case .notYet where reset.startsAt.map({ $0 > readAt }) ?? true:
            return reset.startsAt.map { "\(it) can't be used before \(moment($0))." } ?? "\(it) can't be used yet."
        case .notNow, nil:
            return old.map { "\(it) couldn't be used when last checked, on \($0)." } ?? "\(it) can't be used right now."
        case .now, .notYet, .whenLimitFull:
            break
        }
        if let old {
            return "Last checked on \(old), so you may have used \(isOne ? "it" : "one") already."
        }
        let waits = reset.availability == SavedReset.Availability.whenLimitFull.rawValue
        guard let effect = reset.effect else {
            return waits ? "\(it) can be used once the limit is full." : nil
        }
        // A sentence of its own, or it reads as if the reset came by itself.
        return "\(isOne ? "It" : "Each") \(effect)."
            + (waits ? " You can use \(isOne ? "it" : "one") once that limit is full." : "")
    }

    private static func subject(_ reset: HeldReset) -> String {
        reset.count == 1
            ? reset.name.prefix(1).uppercased() + reset.name.dropFirst()
            : "\(reset.count) \(reset.name)s"
    }

    /// "Sunday, Jan 10 at 14:15". Never "tomorrow": the words may be written
    /// weeks before they are read.
    static func moment(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE, MMM d"
        return "\(formatter.string(from: date)) at "
            + UsageFormatting.clockTime(date, timeZone: calendar.timeZone)
    }
}
