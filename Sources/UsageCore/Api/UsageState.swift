import Foundation

/// User-facing error taxonomy. Every failure mode maps to something readable —
/// an empty or crashed menu bar item is a bug (spec §10).
public enum UsageError: Error, Sendable, Equatable {
    case noCredentials
    case keychainDenied
    case credentialsUnreadable
    case signInExpired
    /// The sign-in is fine but the account's plan can't be used — usually a
    /// payment past due (a provider's own evidence; Claude: the 403 body,
    /// `UsageRefusal`).
    case paymentLapsed
    /// 429. The associated Retry-After seconds feed the backoff, not the UI.
    case rateLimited(retryAfter: TimeInterval?)
    case http(Int)
    case network
    case schema
    case noLocalData
    /// The agent's own tool, asked for the plan's limits, didn't answer in
    /// time (the quota probe, spec §10 amendment 2026-11-21, second).
    /// TRANSIENT — almost always a busy Mac — so it reads as waiting and
    /// retrying, never as a broken harness, and it doesn't back off.
    case agentTimedOut
    /// It answered with something that isn't a limits report.
    case agentOutputUnreadable
    /// It exited with an error, or couldn't be started.
    case agentCommandFailed

    /// `agent` names whichever local agent owns the credentials ("Claude
    /// Code") — the taxonomy itself is provider-neutral.
    public func shortText(agent: String) -> String {
        switch self {
        case .noCredentials: "No \(agent) sign-in found"
        case .keychainDenied: "Keychain access denied"
        case .credentialsUnreadable: "Stored credentials unreadable"
        case .signInExpired: "Sign-in expired — open \(agent)"
        case .paymentLapsed: "Payment due — \(agent) can't use this plan"
        case .rateLimited: "Rate limited — checks paused"
        case .http(let code): "Usage endpoint returned HTTP \(code)"
        case .network: "Network unavailable"
        case .schema: "Unexpected API response"
        case .noLocalData: "No local \(agent) sessions found yet"
        case .agentTimedOut: "\(agent) was slow to answer — asking again soon"
        case .agentOutputUnreadable: "\(agent)'s limits report wasn't readable"
        case .agentCommandFailed: "\(agent) couldn't report its limits"
        }
    }

    /// A failure that is only a wait — the faces say it's being retried,
    /// never "error": the agent's tool timing out on a busy Mac
    /// (2026-11-22). Its code stays `agentTimedOut`, so an older face
    /// still reads it as itself.
    public var isRetrying: Bool { self == .agentTimedOut }

    /// The account's label while its sign-in or its plan has lapsed — how,
    /// in the fewest words. Every face wears it beside THAT account, with
    /// the account's own message, never only in a banner shared by several
    /// (2026-12-03, user-directed). Nil for a reading that merely failed.
    public var accountLabel: String? {
        switch self {
        case .signInExpired: "Sign-in expired"
        case .noCredentials: "Signed out"
        case .paymentLapsed: "Payment due"
        default: nil
        }
    }

    /// The ACCOUNT can't be used at all — no sign-in in its home, or a plan
    /// the vendor refused — so its limits draw as exhausted: the last level
    /// read, the spent-limit red, no forecast. A stale token
    /// (`signInExpired`) is labelled but NOT blocked: the agent refreshes it
    /// on its next run, so the account works and only this app's reading
    /// paused — "can't be used" would be false.
    public var blocksAccount: Bool {
        switch self {
        case .noCredentials, .paymentLapsed: true
        default: false
        }
    }

    public func hint(agent: String) -> String? {
        switch self {
        case .noCredentials: "Sign in to \(agent), then refresh."
        case .keychainDenied: "The login Keychain refused the read — unlock it, then refresh."
        case .signInExpired: "Open \(agent) once; it refreshes the token automatically."
        case .paymentLapsed:
            "Usually a payment past due. Pay or renew the plan; readings resume on their own once it's active."
        case .rateLimited: "The API asked for a pause. Checks back off and resume on their own."
        case .schema: "The undocumented API may have changed shape."
        case .noLocalData: "Run \(agent) once on this Mac — usage is read from its session files."
        case .agentTimedOut:
            "Likely a busy Mac. \(agent) is asked again on its next check while you use it; "
                + "limits already read stay shown."
        case .agentCommandFailed:
            "\(agent) is asked again later, while you use it; limits already read stay shown."
        case .agentOutputUnreadable:
            "A \(agent) update may have changed what it prints; limits already read stay shown."
        case .http, .network, .credentialsUnreadable: nil
        }
    }

    static func from(_ error: CredentialError) -> UsageError {
        switch error {
        case .notFound: .noCredentials
        case .accessDenied: .keychainDenied
        case .unreadable: .credentialsUnreadable
        }
    }

    static func from(_ error: UsageClientError) -> UsageError {
        switch error {
        case .signInExpired: .signInExpired
        case .paymentLapsed: .paymentLapsed
        case .rateLimited(let retryAfter): .rateLimited(retryAfter: retryAfter)
        case .http(let code): .http(code)
        case .network: .network
        case .schema: .schema
        case .noLocalData: .noLocalData
        }
    }
}

/// One normalized usage snapshot, ready to render. Providers assemble it
/// from whatever their payload looks like; nothing downstream sees provider
/// schemas.
public struct Snapshot: Sendable, Equatable {
    public let meters: [Meter]
    public let summary: MenuBarSummary
    public let spendLine: SpendLine?
    public let fetchedAt: Date
    /// From the credentials read for this fetch; nil on cache-served states.
    public let plan: PlanInfo?
    /// As the vendor last reported it — ask `hasEnded(at:)` before showing.
    public let promoCredit: PromoCredit?

    public init(
        meters: [Meter], spendLine: SpendLine? = nil, fetchedAt: Date,
        plan: PlanInfo? = nil, promoCredit: PromoCredit? = nil
    ) {
        self.meters = meters
        self.summary = MeterBuilder.menuBarSummary(from: meters)
        self.spendLine = spendLine
        self.fetchedAt = fetchedAt
        self.plan = plan
        self.promoCredit = promoCredit
    }

    /// The same reading with its meters changed — the one place a snapshot
    /// is rebuilt, so a fact beside the meters can't be dropped on the way.
    public func replacing(meters: [Meter]) -> Snapshot {
        Snapshot(
            meters: meters, spendLine: spendLine, fetchedAt: fetchedAt, plan: plan,
            promoCredit: promoCredit)
    }

    /// The same snapshot re-classified under different thresholds — meters
    /// carry everything leveling needs, so no payload is retained or
    /// re-decoded.
    public func rebuilt(thresholds: Thresholds) -> Snapshot {
        replacing(meters: meters.map { $0.releveled(thresholds: thresholds) })
    }
}

public enum DisplayState: Sendable, Equatable {
    case loading
    case live(Snapshot)
    /// The fetch failed but an earlier snapshot exists — rendered greyed with
    /// a "cached HH:mm" note.
    case cached(Snapshot, error: UsageError)
    case unavailable(UsageError)

    public var snapshot: Snapshot? {
        switch self {
        case .live(let snapshot), .cached(let snapshot, _): snapshot
        case .loading, .unavailable: nil
        }
    }

    public var error: UsageError? {
        switch self {
        case .cached(_, let error), .unavailable(let error): error
        case .loading, .live: nil
        }
    }

    /// True when what's on screen isn't fresh.
    public var isStale: Bool {
        if case .live = self { return false }
        return true
    }
}
