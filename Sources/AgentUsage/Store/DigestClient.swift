import Foundation
import Observation
import UsageCore

/// The app's client mode, per profile: renders ONE profile's section of a
/// daemon-hosted digest. State arrives through the shared `DigestFeed`
/// (rebuilt into the same core types the views already consume — the
/// section projected onto the top level by `LiveState.viewing`, provider
/// cards intact); commands go back over the control socket. Everything
/// this class touches on disk it touches READ-ONLY — the digest, the
/// profile's sample history and window ledger, the provider's pricing
/// cache, and the transcript trees (scans never persist their parse
/// cache) — the lease holder stays the sole writer.
@MainActor
@Observable
final class DigestClient {
    private(set) var state: DisplayState = .loading
    private(set) var predictions: [String: UsagePrediction] = [:]
    /// What covering each forecast crossing would cost, mirrored from the
    /// meters' forecast. Empty when no meter is forecast past its limit —
    /// and when the host predates 0.100.0, which is never "$0 extra".
    private(set) var forecastOvershoots: [String: ForecastOvershoot] = [:]
    private(set) var samples: [UsageSample] = []
    private(set) var windowOutcomes: [WindowOutcome] = []
    private(set) var profiles: [String: WeeklyProfile] = [:]
    private(set) var activity: [DailyActivity] = []
    private(set) var tokenTimeline: [TokenSlot] = []
    private(set) var sessions: [SessionSummary] = []
    private(set) var pricing: PricingTable
    /// The host engine's status card, mirrored from the digest. Nil when the
    /// host publishes none — absent is not healthy.
    private(set) var serviceStatus: ServiceStatusCard?
    /// The host engine's release card, mirrored from the digest. Nil when
    /// the host runs no updater — absent is never "up to date".
    private(set) var appUpdate: AppUpdateCard?
    /// The host engine's presence card, mirrored from the digest. Nil when
    /// the host tracks no accounts — absent is never "no account".
    private(set) var accountPresence: AccountPresenceCard?
    /// The host engine's pending notices, mirrored from the digest. Nil when
    /// the host publishes none (a daemon before 0.93.0).
    private(set) var notices: NoticesCard?
    /// The account's running promotions, mirrored from the digest.
    private(set) var promotions: [Promotion] = []
    /// The account's saved limit resets, mirrored from the digest.
    private(set) var savedResets: SavedResetsStatus?
    /// The host engine's incidents within retention, mirrored from the
    /// digest — the charts' outage floor. Empty when the host publishes
    /// none (no status feed, or a daemon before 0.94.0).
    private(set) var outages: [OutageSpan] = []

    /// Label-level attribution timeline rebuilt from the digest's epoch
    /// table: labels arrive already disambiguated, so a label IS an
    /// identity here, and the timeline rule runs unchanged. Enough for the
    /// sidebar's row labels; a client never re-derives the labels
    /// themselves.
    var presenceTimeline: AccountTimeline? {
        guard let card = accountPresence else { return nil }
        let epochs = card.epochs.map { epoch in
            AccountEpoch(
                account: AccountIdentity(
                    accountUuid: epoch.label, organizationUuid: "",
                    email: epoch.label),
                firstObservedAt: epoch.firstObservedAt,
                lastObservedAt: epoch.lastObservedAt,
                closedAt: epoch.closed ? epoch.lastObservedAt : nil)
        }
        return AccountTimeline(epochs: epochs)
    }
    /// Optimistic: set when this process asks for a refresh, cleared when
    /// the next digest heartbeat lands.
    private(set) var isRefreshing = false
    /// This face's activity provenance. With a local scan it is the local
    /// scan's own — scanning, then the host's cached parse (read-only), then
    /// scanned; with none (`--demo-digest`) it is the digest section's.
    private(set) var activityStatus: ActivityStatus?
    /// The host's liveness, as the shared feed last judged it.
    var engineLiveness: EngineLiveness { feed.liveness }
    private(set) var activeInterval: TimeInterval = UsageEngine.defaultInterval
    private(set) var nextRefreshAt: Date?
    private(set) var digestGeneratedAt: Date?
    /// The digest's engine facts the façade forwards verbatim.
    private(set) var paceMultiplierMirror = 1
    private(set) var apiBudgetMirror: (used: Int, ceiling: Int, fraction: Double) =
        (0, RequestLedger.defaultCeiling, 0)

    let provider: any UsageProvider
    let localActivity: (any LocalActivitySource)?
    private let scansLocally: Bool
    /// Whether this account offers sessions: its local source says so — or,
    /// in a `--demo-digest` run that reads no transcript, the digest carried
    /// some, so the panel's Sessions strip can be drawn (and checked) from
    /// fixture data. A demo session has no detail behind it.
    var providesSessions: Bool {
        scansLocally ? (localActivity?.providesSessions ?? false) : !sessions.isEmpty
    }
    private(set) var isShutDown = false
    /// True while the host's digest carries no section for this profile —
    /// a pre-profile daemon asked about a second account, or a profile the
    /// host hasn't reconciled yet.
    private(set) var isUnknownToHost = false

    let profileID: String
    private let bundleID: String
    private let feed: DigestFeed
    private let history: UsageHistory
    private let windowLedger: WindowLedger
    private let supportDirectory: URL
    private let pricingService: PricingService
    private var lastScan: Date?
    private var isScanning = false

    /// TWO ids, never one (0.101.0, user-reported: Codex's card drew no
    /// percent line and scaled its model curves to the plot). `profileID` is
    /// the flat KEY — the digest's section and the socket's verbs. `storageID`
    /// is the account's directory name. Every harness's standard account is
    /// `default` on disk, so a key used as a path reads `codex/codex/`: a
    /// directory that doesn't exist, and a store with no samples at all.
    init(
        profileID: String, storageID: String, provider: any UsageProvider, feed: DigestFeed,
        bundleID: String, scansLocally: Bool = true
    ) {
        self.profileID = profileID
        self.provider = provider
        self.feed = feed
        self.bundleID = bundleID
        let support = StorageScope.supportDirectory(
            bundleID: bundleID, providerID: provider.id, profileID: storageID)
        let providerSupport = StorageScope.providerDirectory(
            bundleID: bundleID, providerID: provider.id)
        // `--demo-digest`: no transcript is read at all — activity comes
        // from the digest (`apply`), so nothing of this Mac reaches a demo.
        self.scansLocally = scansLocally
        self.localActivity = scansLocally ? provider.makeLocalActivity(cacheDirectory: support) : nil
        self.history = UsageHistory(
            directory: support, relabel: { provider.currentMeterLabel(forStored: $0) })
        self.windowLedger = WindowLedger(directory: support)
        self.supportDirectory = support
        self.pricingService = PricingService(
            cacheDirectory: providerSupport, fallback: provider.bundledRates,
            selector: provider.pricingSelector)
        self.pricing = pricingService.current()

        activityStatus = localActivity == nil ? nil : .scanning
        applyFromFeed()
        reloadArtifacts()
        warmStart()
        observeFeed()
    }

    /// The digest heartbeat's age — the registry's takeover check reads it.
    var digestStaleness: (generatedAt: Date, nextPollAt: Date?)? {
        feed.digestStaleness
    }

    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
    }

    // MARK: - Commands (socket)

    func refresh() {
        isRefreshing = true
        send(ClientVerbs.refresh(profileID: profileID, legacyHost: feed.isLegacyHost))
    }

    func setActiveInterval(_ interval: TimeInterval) {
        activeInterval = interval  // optimistic; the next digest confirms
        send(.setInterval(seconds: interval))
    }

    func thresholdsChanged() {
        send(.settingsChanged)
    }

    func refreshPricingNow() {
        send(.refreshPricing)
    }

    func requestProviderSwitch(_ id: String) {
        send(.setProvider(id: id))
    }

    /// Asks the host for a fresher status card (decision D6). Only when one
    /// exists and has aged: a host publishing no card has nothing to refresh,
    /// and one just polled would answer with the same bytes.
    func pokeServiceStatusIfAging() {
        guard UsageStore.cardIsAging(serviceStatus) else { return }
        send(.refreshStatus)
    }

    /// Asks the host to check the release feed now (Settings' "Check Now").
    func requestUpdateCheck() {
        send(.checkUpdates)
    }

    // The notice verbs go to the ledger's one writer; the next digest
    // heartbeat carries the result back (a dismissed row simply leaves
    // `notices.items`). Optimistic local edits would only race it.
    func markNoticesSeen(_ ids: [String]) {
        send(.markNoticesSeen(ids: ids))
    }

    func dismissNotice(id: String) {
        send(.dismissNotice(id: id))
    }

    func dismissAllNotices() {
        send(.dismissAllNotices)
    }

    private func send(_ command: ControlCommand) {
        feed.send(command)
    }

    // MARK: - Local read-only work

    /// Same 60s throttle as the engine's scan, force included — but never
    /// persisting the parse cache, and never seeding the color ledger
    /// (that is the engine's job).
    func scanActivity(force: Bool = false) {
        guard !isShutDown, !isScanning, let source = localActivity else { return }
        if !force, let last = lastScan, Date().timeIntervalSince(last) < 60 { return }
        lastScan = Date()
        isScanning = true
        Task.detached(priority: EngineWork.heavy) { [weak self] in
            let scan = source.scanTranscriptsReadOnly(now: Date())
            let activity = ActivityMerge.merge(
                transcripts: scan.daily, prompts: source.scanPromptDays())
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.activity = activity
                self.tokenTimeline = scan.timeline
                self.sessions = scan.sessions
                self.activityStatus = .scanned(at: Date())
                self.isScanning = false
            }
        }
    }

    /// The host's last complete scan at once, read from its parse cache
    /// without writing it (`LocalActivitySource.cachedScan`), then this
    /// face's own read-only scan — the same order the engine starts in.
    private func warmStart() {
        guard let source = localActivity else { return }
        // The cached pass is the bounded step a person waits on (0.72 s at
        // user-initiated, 52.7 s at utility under load — docs/DAEMON.md).
        Task.detached(priority: EngineWork.startup) { [weak self] in
            let cached = source.cachedScan(now: Date())
            let merged = cached.map {
                ActivityMerge.merge(transcripts: $0.scan.daily, prompts: source.scanPromptDays())
            }
            await MainActor.run { [weak self] in
                guard let self, !self.isShutDown else { return }
                // A scan that landed first (the feed's own) already did the
                // full pass: neither the cached data nor a second scan.
                let scanned = self.activityStatus?.state == .scanned
                if let cached, let merged, self.activityStatus?.isScanning ?? false {
                    self.activity = merged
                    self.tokenTimeline = cached.scan.timeline
                    self.sessions = cached.scan.sessions
                    self.activityStatus = .cached(asOf: cached.asOf)
                }
                if !scanned { self.scanActivity(force: true) }
            }
        }
    }

    func sessionDetail(id: String) async -> SessionDetail? {
        guard !isShutDown, let source = localActivity, source.providesSessions
        else { return nil }
        let work = Task.detached(priority: .userInitiated) {
            source.sessionDetail(id: id)
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    // MARK: - Digest intake

    /// Tracking is one-shot and re-arms itself: every heartbeat the feed
    /// decodes lands here once, and this profile's section is what gets
    /// applied.
    private func observeFeed() {
        guard !isShutDown else { return }
        let feed = feed
        withObservationTracking {
            _ = feed.digest
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isShutDown else { return }
                self.applyFromFeed()
                self.reloadArtifacts()
                // The digest changing usually means the engine scanned or
                // fetched; follow with our own read-only scan (throttled).
                self.scanActivity()
                self.observeFeed()
            }
        }
    }

    private func applyFromFeed() {
        guard let digest = feed.digest else { return }
        guard let section = digest.viewing(profile: profileID) else {
            isUnknownToHost = true
            return
        }
        isUnknownToHost = false
        apply(section)
    }

    private func apply(_ digest: LiveState) {
        digestGeneratedAt = digest.engine.generatedAt
        if !scansLocally {
            activity = DigestActivity.daily(from: digest.activity)
            sessions = DigestActivity.sessions(from: digest.sessions, models: digest.models)
            activityStatus = digest.activityStatus
        }
        serviceStatus = digest.serviceStatus
        appUpdate = digest.appUpdate
        accountPresence = digest.accountPresence
        notices = digest.notices
        promotions = digest.engine.promotions?.map(\.promotion) ?? []
        savedResets = digest.engine.savedResets
        outages = digest.outages ?? []
        nextRefreshAt = digest.engine.nextPollAt
        activeInterval = digest.engine.activeIntervalSeconds
        paceMultiplierMirror = digest.engine.paceMultiplier
        if let used = digest.engine.apiBudgetUsed,
           let ceiling = digest.engine.apiBudgetCeiling {
            apiBudgetMirror = (used, ceiling, digest.engine.apiBudgetFraction ?? 0)
        }
        isRefreshing = false

        let meters = digest.meters.map { mirror in
            Meter(
                id: mirror.id, label: mirror.label, percent: mirror.percent,
                resetsAt: mirror.resetsAt, level: Self.level(mirror.level),
                rank: mirror.rank, limitWindow: mirror.limitWindow,
                rateWindow: mirror.rateWindowSeconds,
                forcesWarning: mirror.forcesWarning,
                scopedModelName: mirror.scopedModelName, modelScope: mirror.modelScope)
        }
        var rebuilt: [String: UsagePrediction] = [:]
        var rebuiltOvershoots: [String: ForecastOvershoot] = [:]
        for mirror in digest.meters {
            guard let forecast = mirror.forecast else { continue }
            rebuiltOvershoots[mirror.label] = forecast.overshoot
            rebuilt[mirror.label] = UsagePrediction(
                ratePerHour: forecast.ratePerHour,
                baselineRatePerHour: forecast.baselineRatePerHour,
                paceFactor: forecast.paceFactor,
                basis: Self.basis(forecast.basis),
                projectedAtReset: forecast.projectedAtReset,
                exhaustsAt: forecast.exhaustsAt,
                verdict: Self.verdict(forecast.verdict),
                rawVerdict: Self.verdict(forecast.rawVerdict),
                severity: forecast.severity,
                text: forecast.caption ?? "",
                curve: forecast.curve.map {
                    UsagePrediction.Point(t: $0.t, percent: $0.percent)
                },
                projectedUnclamped: forecast.projectedUnclamped)
        }
        predictions = rebuilt
        forecastOvershoots = rebuiltOvershoots

        if let fetchedAt = digest.engine.fetchedAt {
            let plan: PlanInfo? =
                digest.engine.planSubscriptionType == nil
                    && digest.engine.planRateLimitTier == nil
                    && digest.engine.planDisplayName == nil
                ? nil
                : PlanInfo(
                    subscriptionType: digest.engine.planSubscriptionType,
                    rateLimitTier: digest.engine.planRateLimitTier,
                    displayName: digest.engine.planDisplayName)
            let snapshot = Snapshot(
                meters: meters,
                spendLine: digest.engine.spend.map {
                    SpendLine(
                        usedMinor: $0.usedMinor, limitMinor: $0.limitMinor,
                        currency: $0.currency, exponent: $0.exponent)
                },
                fetchedAt: fetchedAt,
                plan: plan,
                promoCredit: digest.engine.promoCredit?.credit)
            if digest.engine.stale {
                state = .cached(snapshot, error: Self.error(digest.engine.error))
            } else {
                state = .live(snapshot)
            }
        } else if let error = digest.engine.error {
            state = .unavailable(Self.error(error))
        } else {
            state = .loading
        }
    }

    /// Samples, outcomes, and the pricing cache change only when the engine
    /// writes them — the digest heartbeat is the reload signal.
    private func reloadArtifacts() {
        samples = history.load()
        windowOutcomes = windowLedger.load()
        pricing = pricingService.current()
        recomputeProfiles()
    }

    /// Profiles are pure functions of the samples — recomputed locally, the
    /// same off-main hop the engine makes.
    private func recomputeProfiles() {
        guard let meters = state.snapshot?.meters else { return }
        let samples = samples
        let labels = meters.map(\.label)
        let support = supportDirectory
        Task.detached(priority: EngineWork.heavy) { [weak self] in
            // The engine's file, read here so both learn the same week.
            let offers = PromotionDates(directory: support).spans
            var fresh: [String: WeeklyProfile] = [:]
            for label in labels {
                if let profile = WeeklyProfile.build(
                    samples: samples, label: label, excluding: offers) {
                    fresh[label] = profile
                }
            }
            await MainActor.run { [weak self] in
                self?.profiles = fresh
            }
        }
    }

    // MARK: - Digest vocabulary → core types

    private static func level(_ name: String) -> DisplayLevel {
        switch name {
        case "warning": .warning
        case "critical": .critical
        default: .normal
        }
    }

    private static func verdict(_ name: String) -> UsagePrediction.Verdict {
        switch name {
        case "yellow": .yellow
        case "red": .red
        default: .green
        }
    }

    private static func basis(_ name: String) -> UsagePrediction.Basis {
        switch name {
        case "windowAverage": .windowAverage
        case "weeklyProfile": .weeklyProfile
        default: .recentOnly
        }
    }

    private static func error(_ status: ErrorStatus?) -> UsageError {
        guard let status else { return .network }
        return LiveStateBuilder.usageError(code: status.code, httpStatus: status.httpStatus)
    }
}
