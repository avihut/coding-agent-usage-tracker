import Foundation

/// One metered AI subscription and the local agent that spends it, bundled
/// behind a seam. Everything vendor-specific lives in an implementation of
/// this protocol — where credentials sit, how the quota endpoint speaks and
/// parses, where the agent leaves traces on disk, how its model ids read,
/// which product pages to link. Everything downstream — prediction engine,
/// history, charts, panel — runs on the normalized types a provider
/// produces (`Meter`, `Snapshot`, `DailyActivity`, `TokenTally`) and never
/// names a vendor.
///
/// Exactly one provider is active per app instance; this is a seam for
/// adopting other agents, not for metering several VENDORS at once. Several
/// HOMES of the one active provider may be metered side by side (profiles,
/// v0.96.0): `withHome` retargets an instance at another directory, and
/// every path it reads follows.
public protocol UsageProvider: Sendable {
    /// Stable machine id ("claude") — safe to embed in cache paths and keys.
    var id: String { get }
    /// The metered subscription, as marketing names it ("Claude").
    var serviceName: String { get }
    /// The local agent whose sign-in and traces this provider reads
    /// ("Claude Code") — error text and settings copy name it.
    var agentName: String { get }
    /// Who announces limit resets in a sentence this provider can read
    /// ("Anthropic"), for the Alerts card to name. Nil where nobody does.
    var announcer: String? { get }
    /// Product pages the UI may link to; absent links hide their buttons.
    var links: ProviderLinks { get }
    /// The one-character mark drawn ahead of the menu bar digits — vendor
    /// identity ("✳︎" for Claude), not app branding.
    var menuBarGlyph: String { get }
    /// The vendor's own logo, where the app may carry it: it stands in the
    /// app's windows instead of `menuBarGlyph`. The digest, the command line
    /// and the terminal view keep the character. Nil = the character
    /// everywhere.
    var logo: ProviderLogo? { get }
    /// The vendor's brand accent — tints the glyph, the heatmap ramp, and
    /// the model palette's first hue. Vendor identity like the glyph; the
    /// app's own branding (icon, name) stays out of the seam.
    var accent: ProviderAccent { get }
    /// Every host this provider's usage fetches contact. The settings
    /// privacy card renders exactly this list (plus the app's own pricing
    /// feed host) — adding a destination is a spec §10 amendment, not a
    /// code detail.
    var networkDestinations: [String] { get }
    /// This provider's public status page, when it publishes one. Nil means
    /// the provider ships no status tracking at all — every status surface
    /// simply doesn't exist for it.
    ///
    /// Deliberately NOT part of `networkDestinations`: that list's emptiness
    /// is what makes a provider "local" (no budget gauge, refresh = rescan),
    /// and a status feed must never flip that classification. The privacy
    /// card renders this host on its own line instead. Adding one is a spec
    /// §10 amendment, same as any other destination.
    var statusFeed: StatusFeed? { get }
    /// Where the agent records which account is signed in, when the
    /// provider can read one — the account-presence seam (spec §10
    /// amendment 2026-08-25). Nil means the provider tracks no accounts
    /// and every presence surface simply doesn't exist for it. Sources are
    /// local-only, read-only, and never credential stores; the privacy
    /// card renders the source's path on its own line.
    var accountIdentity: (any AccountIdentitySource)? { get }
    /// How to list the limit resets an account has saved, when the vendor
    /// has such a list (spec §10 amendment 2026-12-25). Nil = there is no
    /// such thing, no switch and no line. With one, nothing is asked for a
    /// sign-in until a person was shown the notice about it, or turned it on.
    var savedResets: (any SavedResetsSource)? { get }
    /// Variables the agent sets for the commands it runs: with one of them set
    /// it is no person that reads the terminal (`AgentShell`).
    var agentShellVariables: [String] { get }
    /// Whether the agent's traces record tokens at all. False for an agent
    /// whose activity is prompt counts only — a cross-agent consumption
    /// total names it ("reports no tokens") instead of counting it as zero.
    var reportsTokens: Bool { get }

    /// Read-only places the agent's access token can be found. Read fresh
    /// every refresh cycle, never cached, never written back (spec §5/§10).
    var credentials: CredentialChain { get }
    /// One quota fetch, raw bytes out — raw so the offline cache can replay
    /// it through `snapshot` later. Throws `UsageClientError` so the
    /// service's retry/backoff taxonomy stays uniform across providers.
    func fetchRawUsage(accessToken: String) async throws -> Data
    /// Provider payload → normalized snapshot. Throws when the bytes don't
    /// parse (surfaced to the user as `.schema`).
    func snapshot(
        fromRawUsage body: Data, fetchedAt: Date, plan: PlanInfo?,
        thresholds: Thresholds
    ) throws -> Snapshot

    /// The agent's on-disk traces, created once and retained (scanners keep
    /// warm caches). Nil when the agent leaves nothing scannable — the
    /// activity section then shows its empty state and cadence relies on
    /// percentages moving. `cacheDirectory` is this provider's scoped
    /// Application Support directory (`StorageScope`), where the scanner
    /// keeps its parse cache.
    func makeLocalActivity(cacheDirectory: URL) -> (any LocalActivitySource)?
    /// The agent's own settings file, for the retention card; nil hides the
    /// card entirely.
    var agentSettings: (any AgentSettingsStore)? { get }

    /// Display cosmetics for this provider's raw model ids.
    var modelCatalog: ModelCatalog { get }
    /// Offline pricing floor for this provider's models — the table used
    /// until (and beneath) the live feed.
    var bundledRates: PricingTable { get }
    /// This provider's slice of the shared pricing feed.
    var pricingSelector: PricingFeedSelector { get }
    /// Provider-declared numeric preferences the settings screen renders
    /// generically — display assumptions like Gemini's daily cap, never
    /// secrets. Empty by default.
    var preferences: [ProviderPreference] { get }
    /// A one-line note that this harness is on its way out and what
    /// succeeds it — shown beside it in Settings and `usage-cli harnesses`.
    /// Nil for every current harness.
    var deprecationNote: String? { get }
    /// The agent's OWN command-line tool, when it can print the plan's
    /// limits (spec §10 amendment 2026-11-21, second — the quota probe). An
    /// engine host given a runner asks it on `AgentQuotaSchedule`'s terms
    /// and hands the reading to `fetchRawUsage(accessToken:quota:)`. Not a
    /// network destination of this app — whatever the tool contacts, it
    /// contacts itself — so it never joins `networkDestinations`; the
    /// privacy card renders its `privacyLines`. Nil = no such tool.
    var quotaCommand: AgentQuotaCommand? { get }
    /// `fetchRawUsage` with the quota probe's newest reading (nil when the
    /// provider declares no command, the host runs no probe, or nothing has
    /// been read yet). Defaults to the plain fetch.
    func fetchRawUsage(accessToken: String, quota: AgentQuotaReading?) async throws -> Data
    /// Whether a rates table lists this model before the harness has run
    /// it — a provider whose feed slice reaches beyond its own models (to
    /// price the ones it CAN run) keeps the listing to what is relevant.
    /// Seen models are always listed. True by default.
    func listsUnseenRate(_ modelID: String) -> Bool
    /// The label this provider writes TODAY for a meter it once wrote under
    /// `stored` (0.101.0). Labels key the stored percent history, so a
    /// provider that renames a meter answers here and the history follows
    /// it — no migration, the file heals on its next append. Identity by
    /// default; an answer must be a pure function of the old label.
    func currentMeterLabel(forStored stored: String) -> String
    /// Where a notification leads when clicked — the incident's report, a
    /// vendor announcement, or (when the vendor keeps no public record of
    /// the event) the meter's own history with the moment lit. Nil = the
    /// row is inert. Default policy in `NoticeDestination.swift`.
    func noticeDestination(for notice: NoticeCard) -> NoticeDestination?

    // MARK: Homes (multi-account metering, spec §10 amendment 2026-09-06)

    /// Whether this agent can run from more than one configuration
    /// directory at once (Claude Code's `CLAUDE_CONFIG_DIR`), each with its
    /// own sign-in — the capability behind the Accounts settings card.
    /// False = exactly one profile, the implicit `default`.
    var supportsMultipleHomes: Bool { get }
    /// The directory this instance reads; nil when the agent has no such
    /// notion (fixed paths, one sign-in).
    var homeDirectory: URL? { get }
    /// The environment variable the agent reads its home from
    /// (`CLAUDE_CONFIG_DIR`) — what lets `usage-cli` answer for the account
    /// a shell is actually running under. Nil = no such variable.
    var homeEnvironmentVariable: String? { get }
    /// This provider retargeted at another home — the same vendor facts,
    /// every path and credential lookup following the new directory.
    /// Providers without homes return themselves.
    func withHome(_ directory: URL) -> any UsageProvider
    /// Candidate homes on this machine beyond the standard one, found by a
    /// directory listing plus read-only stats — nothing credentialed is
    /// opened. Empty when unsupported.
    func discoverHomes() -> [URL]
}

extension UsageProvider {
    public var preferences: [ProviderPreference] { [] }
    public var deprecationNote: String? { nil }
    public var announcer: String? { nil }
    /// Opt-in: a provider without a logo keeps its character.
    public var logo: ProviderLogo? { nil }
    public var quotaCommand: AgentQuotaCommand? { nil }
    public func fetchRawUsage(accessToken: String, quota: AgentQuotaReading?) async throws -> Data {
        try await fetchRawUsage(accessToken: accessToken)
    }
    public func listsUnseenRate(_ modelID: String) -> Bool { true }
    public func currentMeterLabel(forStored stored: String) -> String { stored }
    /// Opt-in: a provider without a declared feed tracks no status.
    public var statusFeed: StatusFeed? { nil }
    /// Opt-in: a provider without a declared source tracks no accounts.
    public var accountIdentity: (any AccountIdentitySource)? { nil }
    /// Opt-in: most vendors have no saved resets to list.
    public var savedResets: (any SavedResetsSource)? { nil }
    public var agentShellVariables: [String] { [] }
    /// Opt-out: traces carry tokens unless the provider says otherwise.
    public var reportsTokens: Bool { true }
    /// Opt-in: one home, the implicit default profile.
    public var supportsMultipleHomes: Bool { false }
    public var homeDirectory: URL? { nil }
    public var homeEnvironmentVariable: String? { nil }
    public func withHome(_ directory: URL) -> any UsageProvider { self }
    public func discoverHomes() -> [URL] { [] }
}

/// Where a provider's service health can be read. One case today — the
/// Atlassian Statuspage format nearly every vendor runs — but a kind, not a
/// bare URL, so a provider on a different format is a new case here rather
/// than a special path through the poller.
public enum StatusFeed: Sendable, Equatable {
    /// `base` is the API root (`https://status.claude.com`); `pageURL` is
    /// where a human is sent.
    case statuspage(base: URL, pageURL: URL)

    /// The host the privacy card names — the §10 declaration, rendered.
    public var host: String {
        switch self {
        case .statuspage(let base, _): base.host() ?? base.absoluteString
        }
    }

    public var pageURL: URL {
        switch self {
        case .statuspage(_, let pageURL): pageURL
        }
    }
}

/// One provider-declared numeric preference. `key` is the full UserDefaults
/// key, already provider-scoped by convention ("gemini.dailyRequestCap");
/// the provider reads it itself wherever the value matters.
public struct ProviderPreference: Sendable, Identifiable {
    public let key: String
    public let title: String
    public let note: String
    public let defaultValue: Int
    public let range: ClosedRange<Int>
    public let step: Int

    public var id: String { key }

    public init(
        key: String, title: String, note: String,
        defaultValue: Int, range: ClosedRange<Int>, step: Int
    ) {
        self.key = key
        self.title = title
        self.note = note
        self.defaultValue = defaultValue
        self.range = range
        self.step = step
    }
}

/// A provider's brand accent as plain sRGB components — UsageCore stays
/// UI-framework-free, so the app maps this into its own color types.
public struct ProviderAccent: Sendable, Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Product pages a provider can point the UI at.
public struct ProviderLinks: Sendable, Equatable {
    /// Where the user changes their plan.
    public let planUpgrade: URL?
    /// The service's own usage dashboard.
    public let usageSettings: URL?
    /// Where the user pays or renews — the way out of `paymentLapsed`.
    public let billing: URL?

    public init(planUpgrade: URL? = nil, usageSettings: URL? = nil, billing: URL? = nil) {
        self.planUpgrade = planUpgrade
        self.usageSettings = usageSettings
        self.billing = billing
    }
}

/// The local agent's on-disk traces. Read-only by contract (spec §10):
/// implementations never write inside the scanned trees.
public protocol LocalActivitySource: Sendable {
    /// Directories whose writes mean "the agent is active right now" — the
    /// FSEvents signal that snaps the poll cadence back to the user's pace.
    var watchDirectories: [URL] { get }
    /// Shown by the settings retention card ("~/.claude/projects").
    var displayPath: String { get }
    /// Every path the source reads, one privacy-card row each. Defaults to
    /// `[displayPath]`; a source reading more than one kind of file names
    /// each.
    var displayPaths: [String] { get }
    /// Daily aggregates plus the recent per-minute timeline, from the
    /// agent's transcripts.
    func scanTranscripts(now: Date) -> TranscriptScan
    /// The same scan with the parse cache never written — for read-only
    /// consumers (usage-cli, the app rendering a daemon's digest), so the
    /// engine host stays the sole cache writer.
    func scanTranscriptsReadOnly(now: Date) -> TranscriptScan
    /// The previous complete scan exactly as its parse cache saved it — no
    /// stat, no parse, no write — and when that scan finished (the cache
    /// file's mtime). What a starting host publishes at once, marked with
    /// that real age, while the full re-validation runs behind it (2026-11-21:
    /// a starved first scan published 0 tokens for minutes). Nil when there
    /// is no usable cache, and from a source that keeps none.
    func cachedScan(now: Date) -> CachedScan?
    /// Per-day prompt counts from a log that outlives transcript cleanup;
    /// empty when the agent keeps no such log.
    func scanPromptDays() -> [Date: Int]
    /// Disk footprint of the traces, for the retention card's projection.
    func diskUsage(now: Date) -> TranscriptDiskUsage?
    /// Whether this source reconstructs individual sessions — gates the
    /// Sessions window and its menu item ("none yet" is an empty state;
    /// "never" hides the feature).
    var providesSessions: Bool { get }
    /// Full parse of one listed session. Nil when the id is unknown or the
    /// transcript no longer exists on disk. Synchronous and potentially
    /// slow — call off-main.
    func sessionDetail(id: String) -> SessionDetail?
    /// When the agent last wrote a session here — the dormancy signal and
    /// the focus tie-break (D9). Read-only stats; nil when nothing was ever
    /// written.
    func lastActivity(now: Date) -> Date?
    /// How many session files the agent wrote here since `cutoff` — the
    /// focus signal (D9 as amended: volume over a window, not the last
    /// write). Read-only stats; zero when nothing was written.
    func recentActivity(since cutoff: Date) -> Int
    /// The same walk, whole: the file count above plus the local days those
    /// files fall on — what ranks one HARNESS against another, whose file
    /// volumes don't compare (v0.101.0).
    func recentActivitySignal(since cutoff: Date) -> MTimeProbe.Signal
}

extension LocalActivitySource {
    public func cachedScan(now: Date) -> CachedScan? { nil }
    public var providesSessions: Bool { false }
    public var displayPaths: [String] { [displayPath] }
    public func sessionDetail(id: String) -> SessionDetail? { nil }
    /// The capped mtime walk over the watch directories.
    public func lastActivity(now: Date) -> Date? {
        MTimeProbe.signal(directories: watchDirectories, recentSince: .distantPast).newest
    }
    /// The same walk harness detection scores, over the probe's budget.
    public func recentActivity(since cutoff: Date) -> Int {
        recentActivitySignal(since: cutoff).recentFiles
    }
    public func recentActivitySignal(since cutoff: Date) -> MTimeProbe.Signal {
        MTimeProbe.signal(directories: watchDirectories, recentSince: cutoff, cap: ProfileActivity.statCap)
    }
}

/// The one sanctioned write into an agent's own configuration: how long it
/// keeps local transcripts. Nothing else in the agent's settings is ever
/// touched (rule recorded in spec §10 and the repo guidelines).
public protocol AgentSettingsStore: Sendable {
    /// Shown beside the control ("~/.claude/settings.json").
    var displayPath: String { get }
    /// The key's display name in the agent's own vocabulary
    /// ("cleanupPeriodDays").
    var retentionKeyName: String { get }
    /// The agent's own default when the key is absent.
    var defaultRetentionDays: Int { get }
    func readRetentionDays() -> Int?
    /// False when the file couldn't be updated safely (unparseable content
    /// is refused, never overwritten).
    func writeRetentionDays(_ days: Int) -> Bool
}

/// How a provider's raw model ids read on screen. Closures, not a registry:
/// id grammars differ per vendor and new models must display sensibly the
/// day they appear.
public struct ModelCatalog: Sendable {
    /// "claude-fable-5" → "Fable 5".
    public let displayName: @Sendable (String) -> String
    /// Family grouping for rate tables and pickers ("Fable", "Sonnet").
    public let familyName: @Sendable (String) -> String
    /// Sort rank across families — capability tiers first. Ties fall back
    /// to alphabetical at the call site; unknowns should rank last.
    public let familyRank: @Sendable (String) -> Int
    /// Whether this vendor's grammar covers a raw model id — what a UNION of
    /// several harnesses' catalogs dispatches on (v0.101.0, several harnesses
    /// metered at once). A catalog answering alone claims everything, which
    /// is what it has always done.
    public let claims: @Sendable (String) -> Bool
    /// Whether a FAMILY name is one this catalog itself would produce — the
    /// same dispatch for `familyRank`, whose argument is a family, not an id.
    public let claimsFamily: @Sendable (String) -> Bool

    public init(
        displayName: @escaping @Sendable (String) -> String,
        familyName: @escaping @Sendable (String) -> String,
        familyRank: @escaping @Sendable (String) -> Int,
        claims: @escaping @Sendable (String) -> Bool = { _ in true },
        claimsFamily: @escaping @Sendable (String) -> Bool = { _ in true }
    ) {
        self.displayName = displayName
        self.familyName = familyName
        self.familyRank = familyRank
        self.claims = claims
        self.claimsFamily = claimsFamily
    }

    /// Vendor-neutral fallback: ids display as themselves (minus a trailing
    /// 8-digit release date), the first hyphen-word names the family, and
    /// families order alphabetically (every rank equal).
    public static let generic = ModelCatalog(
        displayName: { id in
            guard id != "unknown" else { return "Other" }
            var tokens = id.split(separator: "-").map(String.init)
            if let last = tokens.last, last.count == 8, last.allSatisfy(\.isNumber) {
                tokens.removeLast()
            }
            return tokens.joined(separator: "-")
        },
        familyName: { id in
            id == "unknown" ? "Other" : String(id.split(separator: "-").first ?? "Other")
        },
        familyRank: { _ in 0 }
    )
}
