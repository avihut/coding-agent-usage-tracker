import Foundation

/// The digest's mirror of `Promotion` (2026-12-24, additive): the dates for
/// scripts, the words for faces.
public struct PromotionStatus: Codable, Sendable, Equatable {
    /// "Up to 2x"
    public let label: String
    public let startsAt: Date
    public let endsAt: Date
    /// "Up to 2x usage"
    public let caption: String
    /// "ends Jan 4, 02:00", in the writer's time zone
    public let endsCaption: String

    public init(label: String, startsAt: Date, endsAt: Date, caption: String, endsCaption: String) {
        self.label = label
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.caption = caption
        self.endsCaption = endsCaption
    }

    init(_ promotion: Promotion, timeZone: TimeZone, locale: Locale) {
        self.init(
            label: promotion.label, startsAt: promotion.startsAt, endsAt: promotion.endsAt,
            caption: UsageFormatting.promotionText(label: promotion.label),
            endsCaption: UsageFormatting.promotionEndsText(
                promotion.endsAt, timeZone: timeZone, locale: locale))
    }

    /// Back to the core type, for a client-mode app.
    public var promotion: Promotion {
        Promotion(label: label, startsAt: startsAt, endsAt: endsAt)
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
