import Foundation

extension Promotion {
    /// What its line is called: "Up to 2x usage", else the sentence's own
    /// headline.
    public var caption: String {
        label.map(UsageFormatting.promotionText) ?? words?.headline ?? "Offer"
    }
}

extension UsageFormatting {
    /// "Up to 2x usage" for a label that ends in a multiplier; any other
    /// label says it in its own words.
    public static func promotionText(label: String) -> String {
        label.firstMatch(of: /\d\s?[x×]$/.ignoresCase()) == nil ? label : "\(label) usage"
    }

    /// "ends Jan 4, 02:00". Date and time however near: an offer ends at an
    /// hour, and a phrase that names its day can't go stale in a digest.
    public static func promotionEndsText(
        _ endsAt: Date, timeZone: TimeZone = .current, locale: Locale = .current
    ) -> String {
        "ends \(promotionEnd(endsAt, timeZone: timeZone, locale: locale))"
    }

    static func promotionEnd(_ endsAt: Date, timeZone: TimeZone, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d"
        return "\(formatter.string(from: endsAt)), \(clockTime(endsAt, timeZone: timeZone))"
    }
}
