import Foundation

/// The digest's mirror of `Promotion` (2026-12-24, additive): the dates for
/// scripts, the words for faces.
public struct PromotionStatus: Codable, Sendable, Equatable {
    /// "Up to 2x"; empty for an offer known only by its sentence.
    public let label: String
    public let startsAt: Date
    public let endsAt: Date
    /// "Up to 2x usage", else the sentence's headline
    public let caption: String
    /// "ends Jan 4, 13:00", in the writer's time zone; empty when `endsAt`
    /// isn't the end of anything the caption names.
    public let endsCaption: String
    /// The vendor's own sentence (2026-12-25, additive), absent without one.
    public let words: VendorWords?

    public init(
        label: String, startsAt: Date, endsAt: Date, caption: String, endsCaption: String,
        words: VendorWords? = nil
    ) {
        self.label = label
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.caption = caption
        self.endsCaption = endsCaption
        self.words = words
    }

    init(_ promotion: Promotion, timeZone: TimeZone, locale: Locale) {
        self.init(
            label: promotion.label ?? "", startsAt: promotion.startsAt, endsAt: promotion.endsAt,
            caption: promotion.caption,
            endsCaption: promotion.tellsEnd
                ? UsageFormatting.promotionEndsText(promotion.endsAt, timeZone: timeZone, locale: locale)
                : "",
            words: promotion.words)
    }

    /// Back to the core type, for a client-mode app.
    public var promotion: Promotion {
        Promotion(
            label: label.isEmpty ? nil : label, startsAt: startsAt, endsAt: endsAt,
            tellsEnd: !endsCaption.isEmpty, words: words)
    }

    /// Nil rather than empty when nothing runs, and for an account that
    /// can't be used.
    static func running(
        _ promotions: [Promotion], state: DisplayState, now: Date, timeZone: TimeZone, locale: Locale
    ) -> [PromotionStatus]? {
        guard state.error?.blocksAccount != true else { return nil }
        let running = promotions.filter { $0.isRunning(at: now) }
            .map { PromotionStatus($0, timeZone: timeZone, locale: locale) }
        return running.isEmpty ? nil : running
    }
}
