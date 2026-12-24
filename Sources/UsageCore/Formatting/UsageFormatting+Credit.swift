import Foundation

extension UsageFormatting {
    /// "$75.00 of $100 left" — a promotional credit's amount.
    public static func creditText(_ credit: PromoCredit) -> String {
        "\(amount(credit.remaining, credit)) of \(amount(credit.limit, credit)) left"
    }

    /// "$75.00 left", for a face too narrow for the whole.
    public static func creditShortText(_ credit: PromoCredit) -> String {
        "\(amount(credit.remaining, credit)) left"
    }

    /// "ends in 3h 20m" inside a day, "ends Sat 14:00" inside six, "ends Jan
    /// 9" beyond. A credit runs for weeks, and a bare weekday that far out
    /// would name the wrong week.
    public static func endsText(
        _ endsAt: Date, now: Date, timeZone: TimeZone = .current, locale: Locale = .current
    ) -> String {
        guard endsAt.timeIntervalSince(now) >= 6 * 86400 else {
            return eventPhrase("ends", endsAt, now: now, timeZone: timeZone, locale: locale)
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d"
        return "ends \(formatter.string(from: endsAt))"
    }

    private static func amount(_ value: Double, _ credit: PromoCredit) -> String {
        let text = money(value)
        return credit.currency == "USD" ? text : text.replacingOccurrences(of: "$", with: "\(credit.currency) ")
    }
}
