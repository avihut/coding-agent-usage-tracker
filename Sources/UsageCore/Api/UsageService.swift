import Foundation

/// The whole refresh pipeline: fresh token read → one fetch (with a single
/// transport-only retry) → decode → cache. Returns a renderable state in
/// every failure mode. Provider-agnostic: the injected `UsageProvider` owns
/// where credentials live, how the fetch speaks, and how bytes become a
/// snapshot — this type owns only the orchestration. No UI, no shared state,
/// fully testable.
public struct UsageService: Sendable {
    let provider: any UsageProvider
    let cache: UsageCache
    /// Delay before the one transport retry (spec §6). Injectable so tests
    /// don't sleep.
    let retryDelay: Duration
    /// The provider's quota probe, when its host may run one (spec §10
    /// amendment 2026-11-21, second); nil everywhere else.
    let probe: AgentQuotaProbe?
    /// Never reads a credential and never fetches: every refresh serves the
    /// cache as a network failure would. Only `usaged run-isolated` builds
    /// one — a measuring copy of the engine must not be a second poller of
    /// the person's account, nor read their token.
    let offline: Bool

    public init(
        provider: any UsageProvider,
        cache: UsageCache,
        retryDelay: Duration = .seconds(2),
        probe: AgentQuotaProbe? = nil,
        offline: Bool = false
    ) {
        self.provider = provider
        self.cache = cache
        self.retryDelay = retryDelay
        self.probe = probe
        self.offline = offline
    }

    public func refresh(thresholds: Thresholds = .standard, manual: Bool = false) async -> DisplayState {
        if offline { return fallback(.network, thresholds: thresholds) }
        // The token is re-read every cycle (the agent rotates it) and lives
        // only in this frame for the duration of one request (spec §5).
        let token: String
        let plan: PlanInfo
        do {
            let credential = try provider.credentials.readCredential()
            token = credential.accessToken
            plan = credential.plan
        } catch let error as CredentialError {
            return fallback(.from(error), thresholds: thresholds)
        } catch {
            return fallback(.credentialsUnreadable, thresholds: thresholds)
        }

        // The probe runs on its own schedule and always reports where it
        // stands: its newest reading, and the last attempt's failure.
        let quota = await probe?.refreshIfDue(manual: manual)
        let body: Data
        do {
            body = try await fetchWithOneRetry(token: token, quota: quota?.reading)
        } catch let error as UsageClientError {
            return fallback(.from(error), thresholds: thresholds)
        } catch {
            return fallback(.network, thresholds: thresholds)
        }

        let fetchedAt = Date()
        guard let snapshot = try? provider.snapshot(
            fromRawUsage: body, fetchedAt: fetchedAt, plan: plan, thresholds: thresholds)
        else {
            return fallback(.schema, thresholds: thresholds)
        }
        cache.save(body: body, fetchedAt: fetchedAt)
        // A failed probe leaves the last limits standing, greyed, with the
        // reason — as a snapshot, so focus still sees what there is to lead
        // with (none, when nothing was ever read).
        if let failure = quota?.failure {
            return .cached(snapshot, error: UsageError(quotaFailure: failure))
        }
        return .live(snapshot)
    }

    /// The one other request an account may make, for its saved resets
    /// (`SavedResetsSource`). A token of its own, read fresh like every other
    /// and gone with this frame; its outcome never touches the limits. Whose
    /// token it is, is read after the token: a sign-in in between would send
    /// it for somebody who was shown nothing. Nil when nothing was sent, or
    /// when it was taken back before an answer.
    func savedResets(
        from source: any SavedResetsSource, version: String, isTheirs: @Sendable () -> Bool
    ) async -> SavedResetsOutcome? {
        guard !offline else { return .failed(.offline) }
        guard let credential = try? provider.credentials.readCredential() else {
            return .failed(.signInExpired)
        }
        guard isTheirs(), !Task.isCancelled else { return nil }
        let outcome = await source.ask(accessToken: credential.accessToken, version: version)
        if Task.isCancelled, case .failed(.offline, _) = outcome { return nil }
        return outcome
    }

    /// The cached snapshot alone, no fetch — how a host taking over renders
    /// instantly when its seeded gate (correctly) denies an immediate poll:
    /// data the previous host fetched inside the floor IS current.
    public func cachedSnapshot(thresholds: Thresholds = .standard) -> Snapshot? {
        guard let (body, fetchedAt) = cache.load() else { return nil }
        return try? provider.snapshot(
            fromRawUsage: body, fetchedAt: fetchedAt, plan: nil, thresholds: thresholds)
    }

    /// Exactly one retry, transport failures only — a 401 won't fix itself,
    /// and this runs unattended against an undocumented endpoint (spec §6).
    private func fetchWithOneRetry(token: String, quota: AgentQuotaReading?) async throws -> Data {
        do {
            return try await provider.fetchRawUsage(accessToken: token, quota: quota)
        } catch let error as UsageClientError {
            guard case .network = error else { throw error }
            try? await Task.sleep(for: retryDelay)
            return try await provider.fetchRawUsage(accessToken: token, quota: quota)
        }
    }

    private func fallback(_ error: UsageError, thresholds: Thresholds) -> DisplayState {
        guard let (body, fetchedAt) = cache.load(),
              let snapshot = try? provider.snapshot(
                  fromRawUsage: body, fetchedAt: fetchedAt, plan: nil, thresholds: thresholds)
        else { return .unavailable(error) }
        return .cached(snapshot, error: error)
    }
}
