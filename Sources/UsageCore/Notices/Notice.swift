import Foundation

/// One thing the engine noticed that a person may want to be told about
/// later — the record the notice ledger keeps, in FACTS. Phrasing happens
/// once, in the digest builder (`NoticePhrasing`), so every face repeats the
/// same words and none of them re-derives copy from the facts.
///
/// Two lifecycles share this one shape (user-directed design, 2026-09-05):
/// - an `ongoing` notice is bound to a live condition — an unresolved
///   incident. It cannot be dismissed, and when the condition ends it
///   becomes its own epilogue in place: `ongoing` flips off, `endedAt` is
///   set, and `seenWhileOngoing` remembers whether anyone looked while it
///   ran, because the epilogue's copy differs ("Outage ended" vs the full
///   summary of something that came and went unwatched);
/// - an event notice — the vendor's mid-window reset — is born ended and
///   dismissable.
///
/// `seenAt` and `dismissedAt` are separate states: seen means some face
/// rendered the notice while it was pending; dismissed is the person's
/// click. The menu bar indicator keys off dismissal (a glance is not a
/// decision), the epilogue copy keys off seen.
public struct Notice: Codable, Sendable, Equatable, Identifiable {
    /// The kinds this build knows. Stored as a String on the wire and in
    /// the ledger so a kind a newer build recorded still decodes here.
    public enum Kind: String, Sendable {
        /// The vendor emptied the meters inside a window
        /// (`ResetCliffs.Cliff.Kind.midWindow`, observed on any meter —
        /// `VendorGrants` semantics: one account-wide event).
        case reset
        /// An incident on the provider's status page.
        case outage
        /// Another agent home was found beside the standard one, signed in
        /// and used, that nobody has enrolled or dismissed (D2, v0.96.0).
        case profileFound
        /// A promotion the vendor is running for this account (2026-12-24).
        case promotion
        /// The same promotion, about to end.
        case promotionEnding
        /// A saved limit reset the account can use (2026-12-25). Not `reset`,
        /// which is one that already happened.
        case resetAvailable
        /// The same one, before it is lost.
        case resetEnding
        /// Saved resets are asked for from the start, and what that risks.
        case savedResetsOn
    }

    /// Stable across processes and re-observations: `reset|<epoch seconds
    /// of the grant, to the minute>` or `outage|<incident id>`.
    public let id: String
    public let kind: String
    /// When the thing happened — the grant instant, the incident's start.
    public let occurredAt: Date
    /// When the condition ended; nil while `ongoing`. An event notice
    /// carries `occurredAt` here too.
    public var endedAt: Date?
    /// The condition is still live — persistent, never dismissable.
    public var ongoing: Bool
    public var seenAt: Date?
    public var dismissedAt: Date?
    /// Set when an ongoing notice closes: was it seen while it ran?
    public var seenWhileOngoing: Bool
    public let recordedAt: Date

    // MARK: Facts by kind

    /// The incident's name.
    public var subject: String?
    /// The incident's impact vocabulary ("minor" | "major" | "critical").
    public var impact: String?
    /// The incident's lifecycle phase, updated while ongoing.
    public var phase: String?
    /// The incident's newest update text.
    public var message: String?
    public var components: [String]
    public var url: String?
    /// The meter whose drop the reset was read from — the one with the
    /// most to say (highest standing percent).
    public var meterLabel: String?
    /// That meter's percent going in.
    public var fromPercent: Int?
    /// The profile (account) the notice belongs to — a reset is one
    /// account's event, an outage is everyone's (nil). Rows written before
    /// profiles existed carry nil and read as the default profile
    /// (`profileIDOrDefault`), which is why default-profile reset ids keep
    /// their pre-profile spelling.
    public var profileID: String?
    /// When the notice stops being true and leaves by itself — a promotion's
    /// end. Nil for everything a person has to dismiss.
    public var expiresAt: Date?
    /// The vendor's own sentence about a promotion (2026-12-25).
    public var words: VendorWords?
    /// Which announced reset the row tells now, and to which sign-in
    /// (`VendorWords.resetKey(account:)`). Nil for every other row.
    public var resetKey: String?
    /// When the row began to tell that one: the vendor can put new words in a
    /// running offer. Absent = since `recordedAt`.
    public var resetSince: Date?
    /// The ones it told before that a person waved away.
    public var dismissedResets: [String]?
    /// What the account's own list says about the announced reset
    /// (`ListVerdict`), where a person lets the app ask for it. Nil = nobody
    /// asked, or no clear answer came.
    public var listVerdict: String?
    /// The saved reset a `resetAvailable` or `resetEnding` row is about.
    var savedReset: SavedResetRow?
    /// The sign-in a `savedResetsOn` row is about.
    public var owner: String?

    /// The account's list beside an announcement (2026-12-25).
    public enum ListVerdict: String, Sendable {
        /// The list has told of a new reset since, and still has one.
        case listed
        /// It had told of one, and has none now. Quiet for good, like the one
        /// before: what the person used is no news.
        case noLonger
        /// A clear answer without any: used, or never given.
        case notListed
        /// A clear answer, and all it has was there long before. One of those
        /// may be the announced one, so it isn't called "used".
        case nothingNew
        /// The answer is still to come.
        case asking
    }

    public init(
        id: String, kind: String, occurredAt: Date, endedAt: Date? = nil,
        ongoing: Bool = false, seenAt: Date? = nil, dismissedAt: Date? = nil,
        seenWhileOngoing: Bool = false, recordedAt: Date,
        subject: String? = nil, impact: String? = nil, phase: String? = nil,
        message: String? = nil, components: [String] = [], url: String? = nil,
        meterLabel: String? = nil, fromPercent: Int? = nil, profileID: String? = nil,
        expiresAt: Date? = nil, words: VendorWords? = nil, resetKey: String? = nil,
        owner: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.occurredAt = occurredAt
        self.endedAt = endedAt
        self.ongoing = ongoing
        self.seenAt = seenAt
        self.dismissedAt = dismissedAt
        self.seenWhileOngoing = seenWhileOngoing
        self.recordedAt = recordedAt
        self.subject = subject
        self.impact = impact
        self.phase = phase
        self.message = message
        self.components = components
        self.url = url
        self.meterLabel = meterLabel
        self.fromPercent = fromPercent
        self.profileID = profileID
        self.expiresAt = expiresAt
        self.words = words
        self.resetKey = resetKey
        self.owner = owner
    }

    public var kindValue: Kind? { Kind(rawValue: kind) }
    /// The vendor's sentence behind it speaks of a reset.
    var announcesReset: Bool { words?.speaksOfReset == true }
    /// Such a one is told loudly, unless the account's own list tells it, has
    /// nothing new, or is about to answer.
    var tellsReset: Bool { announcesReset && listVerdict.flatMap(ListVerdict.init) == nil }
    /// A saved reset: loud, because a missed one can't be brought back.
    public var isSavedReset: Bool { kindValue == .resetAvailable || kindValue == .resetEnding }
    public var isPending: Bool { dismissedAt == nil }
    /// Taken off by a person, who thereby saw it. An offer's row that this app
    /// took off has no `seenAt` (`withdraw`).
    var isWavedAway: Bool { dismissedAt != nil && seenAt != nil }
    /// Only a notice that is not bound to a live condition can be dismissed,
    /// and one a person has to be shown only after that.
    public var isDismissable: Bool { !ongoing && !(isAboutSavedResetsOn && seenAt == nil) }
    public var isPromotion: Bool { kindValue == .promotion || kindValue == .promotionEnding }
    public func hasExpired(at now: Date) -> Bool { expiresAt.map { $0 <= now } ?? false }

    /// A legacy row (no profile recorded) belongs to the default profile.
    public var profileIDOrDefault: String { profileID ?? StorageScope.defaultProfileID }

    /// The vendor reset's identity: to the minute, so two hosts reading the
    /// same pair of polls (or one host re-reading its history on start) name
    /// the same event. The default profile's spelling is the pre-profile
    /// one, so a ledger written by an older build matches what this build
    /// re-derives on start; other profiles insert their id.
    public static func resetID(at: Date) -> String {
        "reset|\(Int(at.timeIntervalSince1970) / 60 * 60)"
    }

    public static func resetID(profileID: String, at: Date) -> String {
        profileID == StorageScope.defaultProfileID
            ? resetID(at: at)
            : "reset|\(profileID)|\(Int(at.timeIntervalSince1970) / 60 * 60)"
    }

    public static func outageID(incidentID: String) -> String {
        "outage|\(incidentID)"
    }

    /// An offer is the account's plus the minute it started: whatever id the
    /// vendor gives it is never read. Its end is left out, so one that is
    /// extended doesn't announce itself twice.
    public static func promotionID(profileID: String, startsAt: Date) -> String {
        "promotion|\(profileID)|\(Int(startsAt.timeIntervalSince1970) / 60 * 60)"
    }

    /// An offer known only by its sentence. Not the id above: it may start at
    /// the same minute as one with a label. Its end is in here because it is
    /// all that tells two of them apart.
    public static func announcementID(
        profileID: String, startsAt: Date, endsAt: Date
    ) -> String {
        "promotion|\(profileID)|\(Int(startsAt.timeIntervalSince1970) / 60 * 60)"
            + "|\(Int(endsAt.timeIntervalSince1970) / 60 * 60)"
    }

    /// "About to end" is about one particular end, so an extension gets its
    /// own.
    public static func promotionEndingID(
        profileID: String, startsAt: Date, endsAt: Date
    ) -> String {
        "promotionEnding|\(profileID)|\(Int(startsAt.timeIntervalSince1970) / 60 * 60)"
            + "|\(Int(endsAt.timeIntervalSince1970) / 60 * 60)"
    }

    /// The discovery's identity is the profile it would become, so a
    /// re-discovery finds the row and stays silent.
    public static func profileFoundID(profileID: String) -> String {
        "profile|\(profileID)"
    }
}
