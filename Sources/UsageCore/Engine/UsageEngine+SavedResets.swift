import Foundation

/// The account's saved limit resets (spec §10 amendment 2026-12-25): asked
/// for only while the switch is on for whoever is signed in, which it isn't
/// before a person was shown the notice (`SavedResetsSwitch`), right after this
/// account's own ordinary request went well, and at most once an hour. Two
/// requests in a row, then; the ordinary ones keep their rhythm, except while
/// the first answer is owed (`UsageEngine+SavedResetsWait`).
extension UsageEngine {
    /// Somebody may have used the switch, been shown the notice, or signed in.
    /// The first look, at the start, only takes note.
    func lookAtSavedResetsSwitch(now: Date = Date()) {
        guard provider.savedResets != nil else { return }
        noteSavedResetsAreOn(now: now)
        let look = SavedResetsLook(owner: savedResetsSignIn, standing: savedResetsStanding)
        guard look != savedResetsKnown else { return }
        let before = savedResetsKnown
        savedResetsKnown = look
        guard let before else { return }
        if look.standing?.isOn != true || look.owner != before.owner { savedResetsRequest?.cancel() }
        if look.standing?.isOn == true { startWaitingForSavedResets(now: now) }
        noteSavedResets(now: Date())
        publishNow()
    }

    /// Whether whoever is signed in still has to be shown the notice.
    func noteSavedResetsAreOn(now: Date) {
        services.notices.mutate {
            NoticeDetector.apply(
                savedResetsOf: savedResetsSignIn, standing: savedResetsStanding, now: now, into: &$0,
                profileID: profileID)
        }
    }

    /// Whoever is signed in now, as `SavedResetsLedger` knows them.
    var savedResetsSignIn: String? {
        guard provider.savedResets != nil else { return nil }
        return (presence?.timeline.current?.account.key).map(SavedResetsLedger.owner)
    }

    var savedResetsStanding: SavedResetsSwitch.Standing? {
        savedResetsSignIn.map(savedResetsSwitch.standing)
    }

    /// Nil while they may not be asked for, whoever is signed in now.
    private var savedResetsOwner: String? {
        savedResetsStanding?.isOn == true ? savedResetsSignIn : nil
    }

    /// When nothing holds the request back any more, the time to read the
    /// notice included.
    func savedResetsSoonest(_ owner: String, at now: Date) -> Date? {
        services.savedResets.soonest(owner, from: savedResetsSwitch.standing(of: owner).from, at: now)
    }

    private func mayAskForSavedResets(_ owner: String, at now: Date) -> Bool {
        services.savedResets.mayAsk(owner, from: savedResetsSwitch.standing(of: owner).from, at: now)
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
            let soonest = owner.flatMap { savedResetsSoonest($0, at: now) }
            return SavedResetsStatus(
                SavedResetsInput(
                    words: source.words, owner: owner, standing: savedResetsStanding,
                    answer: savedResetsAnswer ?? .init(),
                    times: owner.flatMap { ledger.times[$0] },
                    askedSince: owner.flatMap { savedResetsAskedSince($0, at: now) },
                    nextCheckAt: nextRefreshAt.map { max($0, soonest ?? $0) },
                    isStuck: isStuckOnSavedResets(at: now)),
                now: now)
        }
    }

    /// `state` is how the ordinary request just went. Anything but fresh
    /// limits means no request here either.
    func askForSavedResets(after state: DisplayState) async {
        guard let source = provider.savedResets else { return }
        // Another folder of this sign-in may have taken it along.
        noteSavedResetsAreOn(now: clock())
        guard let owner = savedResetsOwner else { return }
        let ledger = services.savedResets
        let now = clock()
        let before = (ledger.answers[owner], ledger.times[owner])
        ledger.noteOrdinary(state.error, for: owner, at: now)
        if case .live = state, !sessionsIndexed, mayAskForSavedResets(owner, at: now) {
            holdSavedResets(for: owner, at: now)
        }
        // Before the first scan "no version" would only mean "not looked yet".
        // One still out from before the Mac slept is as old as the night.
        if case .live(let snapshot) = state, sessionsIndexed, mayAskForSavedResets(owner, at: now),
           !ledger.asking.contains(owner) {
            if let version = source.agentVersion(in: sessions, now: now) {
                willAskForSavedResets?()
                // Read again, last of all before it is sent: somebody else may
                // have signed in a moment ago, or a person turned it off.
                let isTheirs: @Sendable () -> Bool = { [identitySource, savedResetsSwitch, clock] in
                    (identitySource?.currentIdentity()?.key).map(SavedResetsLedger.owner) == owner
                        && savedResetsSwitch.mayAsk(owner, at: clock())
                }
                guard !isShutDown, savedResetsOwner == owner, isTheirs(), ledger.begin(owner, at: now)
                else { return }
                countRequest(at: now)
                let request = Task { [service] in
                    await service.savedResets(from: source, version: version, isTheirs: isTheirs)
                }
                savedResetsRequest = request
                let outcome = await request.value
                savedResetsRequest = nil
                ledger.finish(owner)
                // Not sent, taken back, or another host may hold the files now.
                guard let outcome, !isShutDown else { return }
                // Turned off meanwhile, or somebody else signed in: nothing of
                // the answer is kept.
                guard savedResetsOwner == owner, isTheirs() else {
                    return ledger.rest(after: outcome, for: owner, at: clock())
                }
                ledger.land(outcome.naming(models: snapshot.meters), for: owner, at: clock())
            } else {
                ledger.fail(.noVersion, for: owner, at: now)
            }
        }
        noteSavedResets(now: clock())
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

/// Who was signed in at the last look, and what the switch said for them.
struct SavedResetsLook: Equatable {
    let owner: String?
    let standing: SavedResetsSwitch.Standing?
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
