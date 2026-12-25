import Foundation

/// The account's saved limit resets (spec §10 amendment 2026-12-25): asked
/// for only while a person's switch is on for whoever is signed in, right
/// after this account's own ordinary request went well, and at most once an
/// hour. Two requests in a row, then; the ordinary ones keep their rhythm,
/// except while the first answer is owed (`UsageEngine+SavedResetsWait`).
extension UsageEngine {
    /// The host passes on the person's switch for this folder.
    func allowSavedResets(for identityKey: String?, now: Date = Date()) {
        guard provider.savedResets != nil, savedResetsAllowed != identityKey else { return }
        savedResetsAllowed = identityKey
        if identityKey != nil { startWaitingForSavedResets(now: now) }
        noteSavedResets(now: Date())
        publishNow()
    }

    /// Nil while the switch is off for whoever is signed in now.
    private var savedResetsOwner: String? {
        guard provider.savedResets != nil, let allowed = savedResetsAllowed,
              presence?.timeline.current?.account.key == allowed
        else { return nil }
        return SavedResetsLedger.owner(of: allowed)
    }

    /// Nil while the switch is off, empty before the first answer.
    var savedResetsAnswer: SavedResetsLedger.Answer? {
        savedResetsOwner.map { services.savedResets.answers[$0] ?? .init() }
    }

    func isStuckOnSavedResets(at now: Date) -> Bool {
        savedResetsOwner.map { services.savedResets.isStuck($0, at: now) } ?? false
    }

    /// What the digest says about them; nil for a provider that can't list any.
    func savedResetsStatus(now: Date) -> SavedResetsStatus? {
        provider.savedResets.map { source in
            let owner = savedResetsOwner, ledger = services.savedResets
            let soonest = owner.flatMap { ledger.soonest($0, at: now) }
            return SavedResetsStatus(
                SavedResetsInput(
                    words: source.words, owner: owner, answer: savedResetsAnswer ?? .init(),
                    times: owner.flatMap { ledger.times[$0] },
                    askedSince: owner.flatMap { savedResetsAskedSince($0, at: now) },
                    nextCheckAt: nextRefreshAt.map { max($0, soonest ?? $0) }),
                now: now)
        }
    }

    /// `state` is how the ordinary request just went. Anything but fresh
    /// limits means no request here either.
    func askForSavedResets(after state: DisplayState) async {
        guard let source = provider.savedResets, let owner = savedResetsOwner else { return }
        let ledger = services.savedResets
        let now = Date()
        let before = (ledger.answers[owner], ledger.times[owner])
        ledger.noteOrdinary(state.error, for: owner, at: now)
        if case .live = state, !sessionsIndexed, ledger.mayAsk(owner, at: now) {
            holdSavedResets(for: owner, at: now)
        }
        // Before the first scan "no version" would only mean "not looked yet".
        // One still out from before the Mac slept is as old as the night.
        if case .live(let snapshot) = state, sessionsIndexed, ledger.mayAsk(owner, at: now),
           !ledger.asking.contains(owner) {
            if let version = source.agentVersion(in: sessions, now: now) {
                willAskForSavedResets?()
                // Read again: somebody else may have signed in a moment ago,
                // and this is the one request they haven't agreed to.
                let isTheirs: @Sendable () -> Bool = { [identitySource, savedResetsAllowed] in
                    identitySource?.currentIdentity()?.key == savedResetsAllowed
                }
                guard !isShutDown, savedResetsOwner == owner, isTheirs(), ledger.begin(owner, at: now)
                else { return }
                countRequest(at: now)
                let outcome = await service.savedResets(from: source, version: version, isTheirs: isTheirs)
                ledger.finish(owner)
                // Not sent, or another host may hold the files now.
                guard let outcome, !isShutDown else { return }
                // Turned off meanwhile, or somebody else signed in: nothing of
                // the answer is kept.
                guard savedResetsOwner == owner, isTheirs() else {
                    return ledger.rest(after: outcome, for: owner, at: Date())
                }
                ledger.land(outcome.naming(models: snapshot.meters), for: owner, at: Date())
            } else {
                ledger.fail(.noVersion, for: owner, at: now)
            }
        }
        noteSavedResets(now: Date())
        if before != (ledger.answers[owner], ledger.times[owner]) { publishNow() }
    }

    /// What the account's list has to tell, and what it makes of an
    /// announcement: a clear answer quiets it, because the list tells every
    /// reset it holds, and one on its way holds it back for a while. Anything
    /// less leaves it as loud as with the switch off.
    func noteSavedResets(now: Date) {
        let answer = savedResetsAnswer, isStuck = isStuckOnSavedResets(at: now)
        let status = savedResetsStatus(now: now)
        services.notices.mutate {
            // In one step: a face never sees both loud, or neither.
            let changed = NoticeDetector.apply(
                savedResets: status, now: now, into: &$0, profileID: profileID)
            return NoticeDetector.compare(
                announcedWith: answer, isStuck: isStuck, now: now, into: &$0, profileID: profileID) || changed
        }
    }
}

extension SavedResetsOutcome {
    /// A model's reset takes the name of the one model with a weekly limit of
    /// its own.
    func naming(models meters: [Meter]) -> SavedResetsOutcome {
        guard case .known(let resets) = self else { return self }
        let names = Set(meters.filter { $0.limitWindow == 7 * 86400 }.compactMap(\.scopedModelName))
        let name = names.count == 1 ? names.first : nil
        return .known(SavedReset.merged(resets.map { $0.naming(model: name) }))
    }
}
