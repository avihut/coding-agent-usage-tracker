import Foundation

/// The wait for the first answer about saved resets: how long it lasts, and
/// what the digest says meanwhile. A blank would look like "none", so every
/// way into the wait ends in an answer, a time, or a reason
/// (docs/HARNESSES.md).
extension UsageEngine {
    /// How long the first scan may keep the app from asking before the faces
    /// give it as the reason.
    static let scanPatience: TimeInterval = 600

    // MARK: - One ordinary refresh and what follows it

    func beginSavedResetsTurn() {
        savedResetsTurn = clock()
        // "next check 20:55" and an old "none" turn into "checking…".
        if savedResetsStatus(now: clock())?.stateValue == .waiting { publishSavedResetsChange() }
    }

    func endSavedResetsTurn() {
        savedResetsTurn = nil
        if savedResetsDue(at: Date()) != nil { scheduleNext(onlySooner: true) }
        publishSavedResetsChange()
        didAskForSavedResets?()
    }

    func publishSavedResetsChange() {
        guard savedResetsStatus(now: clock()) != lastPublished?.engine.savedResets else { return }
        publishNow()
    }

    /// Since when the app is asking for this sign-in's: its request is out,
    /// sent for this folder or another, or this folder's refresh will be
    /// followed by one. Before the first scan none follows.
    func savedResetsAskedSince(_ owner: String, at now: Date) -> Date? {
        let ledger = services.savedResets
        if ledger.asking.contains(owner) { return savedResetsTurn ?? ledger.times[owner]?.askedAt }
        guard sessionsIndexed, savedResetsSoonest(owner, at: now) ?? now <= now else { return nil }
        return savedResetsTurn
    }

    // MARK: - Not longer than it has to be

    /// When a refresh would bring the first answer; nil when none is owed, or
    /// when it is being asked for.
    func savedResetsDue(at now: Date) -> Date? {
        guard sessionsIndexed, let status = savedResetsStatus(now: now), let owner = status.owner,
              status.stateValue == .waiting
                || status.problem?.cause == SavedResetsFailure.stillReading.rawValue,
              savedResetsAskedSince(owner, at: now) == nil
        else { return nil }
        return savedResetsSoonest(owner, at: now) ?? now
    }

    /// It may be asked for from now on, or from ten minutes after the notice.
    func startWaitingForSavedResets(now: Date) {
        // Whoever signed in a moment ago is the one the switch is on for.
        observeAccountIdentity(now: now)
        if !sessionsIndexed { savedResetsHeldSince = savedResetsHeldSince ?? now }
        hurrySavedResets(now: now)
    }

    /// An ordinary refresh now, if the floor and a running backoff allow one
    /// and the request may follow it. Else the next one moves up to where they
    /// end; one that comes sooner stays where it is.
    private func hurrySavedResets(now: Date) {
        guard let due = savedResetsDue(at: now) else { return }
        if due <= now { refresh(.activity, now: now) }
        if !isRefreshing { scheduleNext(onlySooner: true) }
    }

    // MARK: - The first scan

    /// The ordinary request went well and the version to name isn't known
    /// yet. For a while that is only a start; then it is the reason.
    func holdSavedResets(for owner: String, at now: Date) {
        let since = savedResetsHeldSince ?? now
        savedResetsHeldSince = since
        if now.timeIntervalSince(since) >= Self.scanPatience {
            services.savedResets.fail(.stillReading, for: owner, at: now)
        }
    }

    /// A scan has landed: what the first one held back needn't wait for the
    /// next ordinary refresh. A launch poll that is still to come keeps its
    /// place in the host's stagger, which ends within the floor.
    func noteSessionsRead() {
        let now = Date()
        let isFarOff = nextRefreshAt.map { $0.timeIntervalSince(now) > TriggerGate.floor } ?? false
        guard savedResetsHeldSince != nil || isFarOff else { return }
        savedResetsHeldSince = nil
        hurrySavedResets(now: now)
    }
}
