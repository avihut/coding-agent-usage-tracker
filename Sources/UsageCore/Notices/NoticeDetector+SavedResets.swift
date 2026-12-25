import Foundation

/// An announced reset beside the list of the resets an account really has.
extension NoticeDetector {
    /// How long an announcement waits for a first clear answer before it is
    /// told without one.
    static let answerPatience: TimeInterval = 2 * 3600

    /// `answer` is nil while the person doesn't let the app ask, and then no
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
        let isClear = answer.checkedAt.map { SavedResetsStatus.isFresh($0, at: now) || !isStuck } ?? false
        // Any reset at all: which of them was announced can't be told, and
        // twice is better than never.
        if isClear, answer.resets.contains(where: { !$0.isOver(at: now) }) { return .listed }
        // "None" counts only from an answer newer than the announcement.
        if isClear, let checkedAt = answer.checkedAt, checkedAt >= announcedAt {
            return .notListed
        }
        // Held back from its first moment or not at all: what has been told
        // loudly isn't taken back for an answer that may never come.
        let isNew = announcedAt == now || notice.listVerdict == Notice.ListVerdict.asking.rawValue
        return isNew && abs(now.timeIntervalSince(announcedAt)) < answerPatience ? .asking : nil
    }
}
