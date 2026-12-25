import Foundation

/// Anthropic's Claude behind the provider seam: plan usage from the OAuth
/// endpoint the Claude app's own Usage screen calls, credentials from Claude
/// Code's sign-in, activity from its local transcripts and prompt history.
/// Every Claude-specific fact the app relies on — hosts, paths, id grammar,
/// limit vocabulary — lives here or in the adapters this type wires up
/// (`UsageClient`, `MeterBuilder`, the scanners).
public struct ClaudeProvider: UsageProvider {
    public let id = "claude"
    public let serviceName = "Claude"
    public let agentName = "Claude Code"
    public let announcer: String? = "Anthropic"
    public let links = ProviderLinks(
        planUpgrade: URL(string: "https://claude.ai/upgrade"),
        usageSettings: URL(string: "https://claude.ai/settings/usage"),
        billing: URL(string: "https://claude.ai/settings/billing"))
    public let menuBarGlyph = "✳︎"
    /// Anthropic terracotta #D97757.
    public let accent = ProviderAccent(red: 0.851, green: 0.467, blue: 0.341)
    public let networkDestinations = ["api.anthropic.com"]
    public let agentShellVariables = ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"]
    /// Anthropic's public status page (spec §10 amendment 2026-08-19).
    /// `status.anthropic.com` 301-redirects here, so the daemon polls the
    /// final host directly and skips the hop on every request.
    public let statusFeed: StatusFeed? = .statuspage(
        base: URL(string: "https://status.claude.com")!,
        pageURL: URL(string: "https://status.claude.com")!)
    /// Claude Code's own identity record (spec §10 amendment 2026-08-25):
    /// `oauthAccount` in this home's `.claude.json`, read-only — with the
    /// promotions the same file caches (amendment 2026-12-24). Never the
    /// Keychain.
    public var accountIdentity: (any AccountIdentitySource)? {
        ClaudeAccountIdentitySource(
            fileURL: home.identityFileURL, displayPath: home.displayPath(of: home.identityFileURL))
    }
    /// The one request that doesn't carry this app's own name.
    public var savedResets: (any SavedResetsSource)? { ClaudeSavedResets(session: client.session) }
    /// The configuration directory this instance reads — `~/.claude` for
    /// the default profile, a `CLAUDE_CONFIG_DIR` for any other. Every
    /// path and the Keychain service name derive from it.
    public let home: ClaudeHome
    public let credentials: CredentialChain
    private let client: UsageClient

    /// `credentials` nil = the home's own standard chain (its
    /// `.credentials.json`, then its Keychain item).
    public init(
        home: ClaudeHome = .standard, credentials: CredentialChain? = nil,
        client: UsageClient = UsageClient()
    ) {
        self.home = home
        self.credentials = credentials ?? .standard(for: home)
        self.client = client
    }

    // MARK: - Homes (multi-account metering, spec §10 amendment 2026-09-06)

    public var supportsMultipleHomes: Bool { true }

    public var homeDirectory: URL? { home.directory }
    public var homeEnvironmentVariable: String? { "CLAUDE_CONFIG_DIR" }

    /// The same vendor, another directory: fresh credential chain, identity
    /// file, scanners and settings for THAT home; the HTTP client is shared
    /// (it holds no per-account state).
    public func withHome(_ directory: URL) -> any UsageProvider {
        ClaudeProvider(home: ClaudeHome(directory: directory, userHome: home.userHome), client: client)
    }

    /// `~/.claude*` directories beside the standard home that Claude Code
    /// has actually run in — the detect-and-offer input. The standard home
    /// is never listed (it is the implicit default profile), and nothing
    /// credentialed is read here.
    public func discoverHomes() -> [URL] {
        ClaudeHome.discoverSiblings(of: .standard(userHome: home.userHome)).map(\.directory)
    }

    /// Where a Claude notification leads. An outage opens its incident
    /// report on status.claude.com (the Statuspage shortlink the feed
    /// carries). A limit reset opens the meter card with the reset lit:
    /// Anthropic publishes NO feed of these — the 2026-09-04 account-wide
    /// reset never appeared on the status page, only in the meters — so
    /// this app's own observation is the only record. Should Anthropic ever
    /// publish one, point `.reset` at it here and nowhere else.
    public func noticeDestination(for notice: NoticeCard) -> NoticeDestination? {
        switch Notice.Kind(rawValue: notice.kind) {
        case .outage:
            return outageDestination(url: notice.url).map { .web($0) }
        case .reset:
            return .meterHistory(meterLabel: notice.meterLabel, at: notice.occurredAt)
        case .profileFound:
            return .accounts
        case .promotion, .promotionEnding, .resetAvailable, .resetEnding:
            return .usagePage(links)
        case .savedResetsOn:
            return nil
        case nil:
            return nil
        }
    }

    public func fetchRawUsage(accessToken: String) async throws -> Data {
        try await client.fetchRawUsage(accessToken: accessToken)
    }

    public func snapshot(
        fromRawUsage body: Data, fetchedAt: Date, plan: PlanInfo?,
        thresholds: Thresholds
    ) throws -> Snapshot {
        let response = try UsageResponse.decode(from: body)
        // The plan under the name Claude Code records for it (the same
        // read-only `oauthAccount` key the identity comes from).
        let recordedName = ClaudeAccountIdentitySource(fileURL: home.identityFileURL)
            .planDisplayName()
        return MeterBuilder.snapshot(
            from: response, fetchedAt: fetchedAt,
            plan: ClaudePlanName.resolve(plan, recordedName: recordedName),
            thresholds: thresholds)
    }

    public func makeLocalActivity(cacheDirectory: URL) -> (any LocalActivitySource)? {
        ClaudeActivitySource(home: home, cacheDirectory: cacheDirectory)
    }

    public var agentSettings: (any AgentSettingsStore)? {
        ClaudeCodeSettings(
            fileURL: home.settingsFileURL, displayPath: home.displayPath(of: home.settingsFileURL))
    }

    public var modelCatalog: ModelCatalog { .claude }

    public var bundledRates: PricingTable { .bundled }

    public var pricingSelector: PricingFeedSelector { .claude }
}

/// Claude Code's on-disk traces: JSONL transcripts under `<home>/projects`
/// (tokens per model) and the prompt-history log that outlives transcript
/// cleanup. Strictly read-only (spec §10).
public struct ClaudeActivitySource: LocalActivitySource {
    private let transcripts: TranscriptScanner
    private let prompts: PromptHistoryScanner
    private let home: ClaudeHome
    private let root: URL
    public let displayPath: String

    public init(home: ClaudeHome, cacheDirectory: URL) {
        let root = home.projectsDirectory
        self.transcripts = TranscriptScanner(root: root, cacheDirectory: cacheDirectory)
        self.prompts = PromptHistoryScanner(fileURL: home.promptHistoryURL)
        self.home = home
        self.root = root
        self.displayPath = home.displayPath(of: root)
    }

    /// Cheap and exact where the generic walk is capped: the prompt history
    /// is rewritten on every prompt, and a new session creates a file in
    /// its project directory (bumping the directory's own mtime), so the
    /// newest write is the newest of history.jsonl and the files inside the
    /// eight most recently changed project directories — never a full walk
    /// of a corpus with thousands of transcripts.
    public func lastActivity(now: Date) -> Date? {
        var newest = MTimeProbe.modified(home.promptHistoryURL)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey]
        let projects = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let recentDirectories = projects
            .compactMap { url -> (URL, Date)? in
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isDirectory == true, let modified = values.contentModificationDate
                else { return nil }
                return (url, modified)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(8)
        for (directory, _) in recentDirectories {
            let signal = MTimeProbe.signal(
                directories: [directory], recentSince: .distantPast, cap: 500, maxDepth: 3)
            if let candidate = signal.newest, newest.map({ candidate > $0 }) ?? true {
                newest = candidate
            }
        }
        return newest
    }

    /// The standard home (`~/.claude/projects`).
    public init(cacheDirectory: URL) {
        self.init(home: .standard, cacheDirectory: cacheDirectory)
    }

    public var watchDirectories: [URL] { [root] }

    public func scanTranscripts(now: Date) -> TranscriptScan {
        transcripts.scan(now: now)
    }

    public func scanTranscriptsReadOnly(now: Date) -> TranscriptScan {
        transcripts.scan(now: now, persistCache: false)
    }

    public func cachedScan(now: Date) -> CachedScan? {
        transcripts.cachedScan(now: now)
    }

    public func scanPromptDays() -> [Date: Int] {
        prompts.scan()
    }

    public func diskUsage(now: Date) -> TranscriptDiskUsage? {
        TranscriptDiskUsage.measure(root: root, now: now)
    }

    public var providesSessions: Bool { true }

    public func sessionDetail(id: String) -> SessionDetail? {
        transcripts.sessionDetail(id: id)
    }
}

/// The retention capability: Claude Code's `cleanupPeriodDays` — the one
/// sanctioned write inside a home.
extension ClaudeCodeSettings: AgentSettingsStore {
    public var retentionKeyName: String { "cleanupPeriodDays" }
    public var defaultRetentionDays: Int { Self.defaultDays }
    public func readRetentionDays() -> Int? { readCleanupPeriodDays() }
    public func writeRetentionDays(_ days: Int) -> Bool { writeCleanupPeriodDays(days) }
}

extension ModelCatalog {
    /// Claude's id grammar and tier ladder. Families are the first display
    /// word, ordered by the model sizes the product names imply —
    /// Fable/Mythos, Opus, Sonnet, Haiku, then the rest.
    public static let claude = ModelCatalog(
        displayName: { claudeDisplayName($0) },
        familyName: { id in
            claudeDisplayName(id).split(separator: " ").first.map(String.init) ?? id
        },
        familyRank: { family in
            switch family.lowercased() {
            case "fable", "mythos": 0
            case "opus": 1
            case "sonnet": 2
            case "haiku": 3
            default: 4
            }
        },
        // The grammar is the prefix: every id this vendor has ever written
        // carries it. `unknown` is the tallies' own placeholder and every
        // catalog reads it as "Other" — the bundled one answers it in a union.
        claims: { id in id.hasPrefix("claude-") || id == "unknown" },
        claimsFamily: { family in
            ["fable", "mythos", "opus", "sonnet", "haiku", "claude", "other"]
                .contains(family.lowercased())
        }
    )
}

/// "claude-fable-5" → "Fable 5", "claude-haiku-4-5-20251001" → "Haiku 4.5"
/// (a trailing 8-digit component is a release date, not a version) — friendly
/// names without a registry to maintain, so new models read sensibly the day
/// they appear.
private func claudeDisplayName(_ id: String) -> String {
    guard id.hasPrefix("claude-") else { return id == "unknown" ? "Other" : id }
    var tokens = id.dropFirst("claude-".count).lowercased()
        .split(separator: "-").map(String.init)
    if let last = tokens.last, last.count == 8, last.allSatisfy(\.isNumber) {
        tokens.removeLast()
    }
    let words = tokens.filter { !$0.allSatisfy(\.isNumber) }
    let numbers = tokens.filter { $0.allSatisfy(\.isNumber) }
    let name = words.map(\.capitalized).joined(separator: " ")
    let version = numbers.joined(separator: ".")
    switch (name.isEmpty, version.isEmpty) {
    case (false, false): return "\(name) \(version)"
    case (false, true): return name
    case (true, false): return "Claude \(version)"
    case (true, true): return id
    }
}
