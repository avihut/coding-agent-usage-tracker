import Foundation

/// The digest's mirror of `PromoCredit` (2026-12-24, additive) — amounts for
/// scripts, words for faces. Each phrase is its own field, so a terminal
/// joins them with its own separator and drops to the short one when the
/// column is narrow.
public struct PromoCreditStatus: Codable, Sendable, Equatable {
    /// In `currency`'s whole units: 75 is $75.
    public let remaining: Double
    public let limit: Double
    public let currency: String
    public let endsAt: Date?
    /// "$75.00 of $100 left"
    public let caption: String
    /// "$75.00 left"
    public let shortCaption: String
    /// "ends Jan 9"; present exactly when `endsAt` is.
    public let endsCaption: String?

    public init(
        remaining: Double, limit: Double, currency: String, endsAt: Date?, caption: String,
        shortCaption: String, endsCaption: String?
    ) {
        self.remaining = remaining
        self.limit = limit
        self.currency = currency
        self.endsAt = endsAt
        self.caption = caption
        self.shortCaption = shortCaption
        self.endsCaption = endsCaption
    }

    /// Nil for a credit that is over: an old cached reading must not go on
    /// publishing one.
    init?(_ credit: PromoCredit, now: Date, timeZone: TimeZone, locale: Locale) {
        guard !credit.hasEnded(at: now) else { return nil }
        self.init(
            remaining: credit.remaining, limit: credit.limit, currency: credit.currency,
            endsAt: credit.endsAt, caption: UsageFormatting.creditText(credit),
            shortCaption: UsageFormatting.creditShortText(credit),
            endsCaption: credit.endsAt.map {
                UsageFormatting.endsText($0, now: now, timeZone: timeZone, locale: locale)
            })
    }

    /// Back to the core type, for a client-mode app.
    public var credit: PromoCredit {
        PromoCredit(remaining: remaining, limit: limit, currency: currency, endsAt: endsAt)
    }
}
