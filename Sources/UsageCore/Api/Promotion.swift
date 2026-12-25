import Foundation

/// A limited-time offer the vendor is running for one account: its limits
/// count differently between two dates ("Up to 2x"). Not a credit and not a
/// meter; nothing about it is a measurement.
public struct Promotion: Codable, Sendable, Equatable {
    /// The vendor's own short label, plain text ("Up to 2x"). Nil for an
    /// offer known only by its sentence (`words`).
    public let label: String?
    public let startsAt: Date
    /// When the entry ends. A face prints it only where `tellsEnd`.
    public let endsAt: Date
    /// The label states an amount, so `endsAt` is the end of THAT. What else
    /// the offer brings (a reset to use by an earlier day) has an end of its
    /// own that only the sentence tells, so without an amount no face shows a
    /// date.
    public let tellsEnd: Bool
    /// The vendor's own sentence about it, where the record has one.
    public let words: VendorWords?
    /// How many times the usual the offer allows at most (2 for "Up to 2x"),
    /// where the vendor's label says so plainly. For the forecast alone: the
    /// digest doesn't carry it.
    public let multiplier: Double?

    public init(
        label: String?, startsAt: Date, endsAt: Date, multiplier: Double? = nil,
        tellsEnd: Bool = true, words: VendorWords? = nil
    ) {
        self.label = label
        self.tellsEnd = tellsEnd && label != nil
        self.words = words
        self.multiplier = multiplier
        self.startsAt = startsAt
        self.endsAt = endsAt
    }

    /// The same to look at. The number is the forecast's business alone, so a
    /// change in it is no reason to redraw or to say anything again.
    func looksLike(_ other: Promotion) -> Bool {
        label == other.label && startsAt == other.startsAt && endsAt == other.endsAt
            && tellsEnd == other.tellsEnd && words == other.words
    }

    /// Judged when it is SHOWN, so an offer hides itself at its end with no
    /// refresh.
    public func isRunning(at now: Date) -> Bool { startsAt <= now && now < endsAt }
}

/// The offers one look at the agent's own record found, and when the agent
/// wrote that record. An empty list from a trustworthy record means "none";
/// a record that can't be trusted means "unknown", and the two must not be
/// mixed up: unknown hides the row but takes nothing back.
public struct PromotionReading: Sendable, Equatable {
    /// Every offer in the record: running, over or still to come.
    public let promotions: [Promotion]
    public let writtenAt: Date?

    public init(promotions: [Promotion], writtenAt: Date?) {
        self.promotions = promotions
        self.writtenAt = writtenAt
    }

    /// An offer can be ended early, and only a newer record would say so.
    public static let maximumAge: TimeInterval = 3 * 86400
    /// Two clocks on one Mac agree; this only forgives rounding.
    static let clockSlack: TimeInterval = 300

    /// Written for the account signed in now: after a switch, the record is
    /// the previous account's until the agent writes it again.
    func belongs(toSignInSince signedInSince: Date?) -> Bool {
        guard let writtenAt else { return false }
        return signedInSince.map { writtenAt >= $0 } ?? true
    }

    func isRecent(at now: Date) -> Bool {
        guard let writtenAt else { return false }
        let age = now.timeIntervalSince(writtenAt)
        return age >= -Self.clockSlack && age <= Self.maximumAge
    }
}
