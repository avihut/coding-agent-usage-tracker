import Foundation

/// An announced reset beside the list of the resets an account really has, and
/// what that list itself has to tell (below).
extension NoticeDetector {
    /// How long an announcement waits for a first clear answer before it is
    /// told without one.
    static let answerPatience: TimeInterval = 2 * 3600
    /// And at most, while nothing has failed for that long: a Mac that slept
    /// hasn't asked yet, and what was used last night isn't news on waking.
    static let answerPatienceUnasked: TimeInterval = 86400
    /// How long an old "nothing new" stands while asking fails. Longer than the
    /// pause after a refusal, or a single one would bring a used reset back.
    static let nothingNewStands = SavedResetsLedger.pause + SavedResetsStatus.patience
    /// How long before an announcement a reset may turn up in the list and
    /// still be the announced one.
    static let listsAhead: TimeInterval = 86400

    /// `answer` is nil while the app may not ask, and then no
    /// row keeps what it said. `isStuck`: the app has tried in vain for a while
    /// (`SavedResetsLedger.isStuck`). Returns whether the ledger changed.
    @discardableResult
    static func compare(
        announcedWith answer: SavedResetsLedger.Answer?, isStuck: Bool = false, now: Date,
        into ledger: inout NoticeLedger,
        profileID: String = StorageScope.defaultProfileID
    ) -> Bool {
        var changed = false
        for notice in ledger.notices
        where notice.announcesReset && notice.profileIDOrDefault == profileID
            && (notice.isPending || answer == nil) {
            let verdict = answer.flatMap { verdict(on: notice, answer: $0, isStuck: isStuck, now: now) }
            changed = ledger.update(id: notice.id) { $0.listVerdict = verdict?.rawValue } || changed
        }
        return changed
    }

    private static func verdict(
        on notice: Notice, answer: SavedResetsLedger.Answer, isStuck: Bool, now: Date
    ) -> Notice.ListVerdict? {
        let announcedAt = notice.resetSince ?? notice.recordedAt
        // An old answer stands until asking fails: after a weekend with the
        // Mac off it is about to be renewed, and what was used by Friday isn't
        // news on Monday.
        let isClear = answer.checkedAt.map { abs(now.timeIntervalSince($0)) < nothingNewStands || !isStuck } ?? false
        // Only an answer from after the announcement says anything about it.
        // Which reset was announced can't be told, and needn't be: the list
        // tells every one it holds, once.
        if let checkedAt = answer.checkedAt, checkedAt >= announcedAt {
            let hasAny = answer.resets.contains { !$0.isOver(at: now) }
            // It has told of a new one, or did just before the agent's own
            // record had the sentence. That holds however old the answer gets.
            if let newAt = answer.newAt, newAt >= announcedAt.addingTimeInterval(-listsAhead) {
                return hasAny ? .listed : .noLonger
            }
            if isClear { return hasAny ? .nothingNew : .notListed }
        }
        // Held back from its first moment or not at all: what has been told
        // loudly isn't taken back for an answer that may never come.
        let isNew = announcedAt == now || notice.listVerdict == Notice.ListVerdict.asking.rawValue
        let waited = abs(now.timeIntervalSince(announcedAt))
        return isNew && waited < (isStuck ? answerPatience : answerPatienceUnasked) ? .asking : nil
    }
}

/// What a row of the panel knows about its saved reset. The rows are the
/// engine's memory of what it told, so a dismissed one stays until the reset is
/// gone.
struct SavedResetRow: Codable, Sendable, Equatable {
    /// `SavedResetsStatus.owner`.
    let owner: String
    /// The count the row told of.
    var told: Int
    /// Which reminder an "ends soon" row is (`ResetReminders.steps`).
    var step: Int?
    /// Under the name it had when it was first seen.
    var held: HeldReset
    /// The answer it is from.
    var checkedAt: Date
}

/// An account's saved resets as notices, recorded by the engine: there with
/// alerts off or refused, and with the app closed. One row for each reset:
/// "ends soon" takes the place of "available", and comes back at its next step
/// even if the last one was dismissed.
extension NoticeDetector {
    /// Takes in the last clear answer, or, without one, nothing at all. Safe to
    /// call with the same answer again: then only the clock moves. Returns
    /// whether the ledger changed.
    @discardableResult
    static func apply(
        savedResets status: SavedResetsStatus?, now: Date, into ledger: inout NoticeLedger,
        profileID: String = StorageScope.defaultProfileID, calendar: Calendar = .current
    ) -> Bool {
        guard let answer = HeldReset.list(in: status, at: now) else { return false }
        var changed = ledger.remove {
            $0.isSavedReset && $0.profileIDOrDefault == profileID && $0.savedReset?.owner != answer.owner
        }
        let rows = ledger.notices.filter { $0.isSavedReset && $0.profileIDOrDefault == profileID }
        let known = rows.compactMap(\.savedReset?.held).reduce(into: [HeldReset]()) { all, held in
            if !all.contains(where: { $0.id == held.id }) { all.append(held) }
        }
        let pairs = ResetMatch.pair(answer.held, with: known)
        let current = zip(answer.held, pairs).map { held, index in
            index.map { held.known(as: known[$0]) } ?? held
        }
        changed = ledger.remove { notice in
            rows.contains { $0.id == notice.id } && !current.contains { $0.id == notice.savedReset?.held.id }
        } || changed
        for held in current {
            changed = tell(held, from: answer, now: now, into: &ledger, profileID: profileID, calendar: calendar)
                || changed
        }
        return changed
    }

    /// Everything of a sign-in whose switch is off, or of a folder that isn't
    /// metered any more: the list is deleted with it.
    @discardableResult
    static func forgetSavedResets(
        in ledger: inout NoticeLedger, where isGone: (_ profileID: String, _ owner: String) -> Bool
    ) -> Bool {
        ledger.remove { notice in
            notice.isSavedReset && (notice.savedReset.map { isGone(notice.profileIDOrDefault, $0.owner) } ?? true)
        }
    }

    private static func tell(
        _ held: HeldReset, from answer: HeldReset.Answer, now: Date, into ledger: inout NoticeLedger,
        profileID: String, calendar: Calendar
    ) -> Bool {
        let availableID = "resetAvailable|\(profileID)|\(held.id)"
        let isMine = { (notice: Notice) in
            notice.profileIDOrDefault == profileID && notice.savedReset?.held.id == held.id
        }
        var changed = false
        let told = ledger.notice(id: availableID)?.savedReset
            .map { held.stillTold($0.told, before: $0.held.total) } ?? 0
        func record(_ kind: Notice.Kind, id: String, at date: Date, step: Int? = nil, told: Int) {
            var notice = Notice(
                id: id, kind: kind.rawValue, occurredAt: date, recordedAt: now, profileID: profileID,
                expiresAt: held.endsAt)
            notice.savedReset = SavedResetRow(
                owner: answer.owner, told: told, step: step, held: held, checkedAt: answer.checkedAt)
            changed = ledger.record(notice, now: now) || changed
        }
        if held.usable > told {
            // New, or one more than before, which is news again.
            changed = ledger.remove(where: isMine) || changed
            record(.resetAvailable, id: availableID, at: now, told: held.usable)
        } else {
            for notice in ledger.notices.filter(isMine) {
                changed = ledger.update(id: notice.id) {
                    $0.savedReset?.told = told
                    $0.savedReset?.held = held
                } || changed
                // No news by itself: whoever lands an answer publishes anyway.
                ledger.update(id: notice.id) { $0.savedReset?.checkedAt = answer.checkedAt }
            }
        }

        let available = ledger.notice(id: availableID)
        let due = held.endsAt.flatMap { endsAt in
            ResetReminders.times(
                seenAt: available?.occurredAt ?? .distantPast, wasTold: available != nil, endsAt: endsAt,
                calendar: calendar).last { $0.at <= now }
        }
        let ending = ledger.notices.first { $0.kindValue == .resetEnding && isMine($0) }
        if let due, ending?.savedReset?.step ?? .max > due.step {
            if let ending { changed = ledger.remove { $0.id == ending.id } || changed }
            record(
                .resetEnding, id: "resetEnding|\(profileID)|\(held.id)|\(due.step)h", at: due.at,
                step: due.step, told: told)
        }
        // "Available" stands while it is true and nothing newer is said. Taken
        // off by us it can come back, dismissed by a person it can't.
        let isShown = held.usable > 0 && due == nil
        changed = ledger.update(id: availableID) {
            if !isShown, $0.isPending {
                $0.withdraw(at: now)
            } else if isShown, !$0.isPending, !$0.isWavedAway {
                $0.dismissedAt = nil
            }
        } || changed
        return changed
    }
}
