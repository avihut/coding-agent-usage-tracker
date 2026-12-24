import Foundation

/// A promotional credit the vendor gave the account: money to use before a
/// date, beside the plan's limits and apart from the paid credits
/// (`SpendLine`). It ENDS, it never resets, so nothing treats its date as a
/// window rolling over.
///
/// Absent ≠ zero: a snapshot carries one only when the vendor reported it. A
/// credit used up but not over yet is a reported zero, and shows as one.
public struct PromoCredit: Sendable, Equatable {
    public let remaining: Double
    public let limit: Double
    /// ISO 4217 ("USD").
    public let currency: String
    /// When what's left is lost; nil when the vendor gave no readable date.
    public let endsAt: Date?

    public init(remaining: Double, limit: Double, currency: String = "USD", endsAt: Date?) {
        self.remaining = remaining
        self.limit = limit
        self.currency = currency
        self.endsAt = endsAt
    }

    /// Judged when it is SHOWN, not when it was read: a reading replayed
    /// from the cache can outlive the credit it carries.
    public func hasEnded(at now: Date) -> Bool {
        endsAt.map { $0 <= now } ?? false
    }
}
