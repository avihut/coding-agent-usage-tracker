import Foundation

/// The usage payload's promotional credit block (`iguana_necktie`).
///
/// NEVER SEEN FILLED BY US: it was null on every response this app has read
/// (last checked 2026-12-24). The shape rests on what other open-source
/// trackers describe (Pane, CodexBar); only the field names are confirmed,
/// on the sibling `seven_day` block of a live response. So every field is
/// read on its own, and one that isn't what we expect counts as missing,
/// never as an error.
///
/// The amounts are whole dollars, not minor units.
public struct UsagePromoCredit: Decodable, Sendable, Equatable {
    public let limitDollars: Double?
    public let usedDollars: Double?
    public let remainingDollars: Double?
    /// When the credit is lost (the block has no recurring reset).
    public let endsAt: Date?
    /// The vendor gave a reason the credit can't be used, whatever it says.
    public let isLocked: Bool

    private enum CodingKeys: String, CodingKey {
        case limitDollars = "limit_dollars"
        case usedDollars = "used_dollars"
        case remainingDollars = "remaining_dollars"
        case endsAt = "resets_at"
        case lockedReason = "locked_reason"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func dollars(_ key: CodingKeys) -> Double? { try? container.decode(Double.self, forKey: key) }
        limitDollars = dollars(.limitDollars)
        usedDollars = dollars(.usedDollars)
        remainingDollars = dollars(.remainingDollars)
        endsAt = (try? container.decode(String.self, forKey: .endsAt)).flatMap(FlexibleISO8601.date(from:))
        isLocked = container.contains(.lockedReason)
            && (try? container.decodeNil(forKey: .lockedReason)) != true
    }
}
