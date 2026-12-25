import Foundation

/// The vendor's promotions as notices: one while an offer is on, one shortly
/// before it ends. Both leave by themselves when the offer is over, and both
/// are quiet (no menu bar dot), unless the first one's sentence speaks of a
/// reset. That one carries the vendor's own sentence; the second never does,
/// because its date is the end of the amount alone.
extension NoticeDetector {
    /// How long before its end an offer is "about to end": a day, or the
    /// last quarter of one shorter than four days.
    static func endingAt(_ promotion: Promotion) -> Date {
        let length = promotion.endsAt.timeIntervalSince(promotion.startsAt)
        return promotion.endsAt.addingTimeInterval(-min(86400, length / 4))
    }

    /// Applies what a record of this sign-in says about one account's offers.
    /// `isRecent` is false for one too old to say what is running NOW: "we
    /// don't know" takes nothing back, so an old record never retires a notice
    /// only for the next fresh one to announce it again. All it may do is tell
    /// an announced reset, which nobody may miss because the app was closed
    /// for a few days. `account` names the sign-in. Returns whether the ledger
    /// changed.
    @discardableResult
    public static func apply(
        promotions: [Promotion], isRecent: Bool = true, account: String = "", now: Date,
        into ledger: inout NoticeLedger, profileID: String = StorageScope.defaultProfileID
    ) -> Bool {
        var changed = false
        var current: Set<String> = []
        for promotion in promotions
        where promotion.isRunning(at: now) && (isRecent || promotion.words?.speaksOfReset == true) {
            let on = promotion.label == nil
                ? Notice.announcementID(
                    profileID: profileID, startsAt: promotion.startsAt, endsAt: promotion.endsAt)
                : Notice.promotionID(profileID: profileID, startsAt: promotion.startsAt)
            let ending = Notice.promotionEndingID(
                profileID: profileID, startsAt: promotion.startsAt, endsAt: promotion.endsAt)
            current.formUnion([on, ending])
            // A version from before promotions titles the row with this.
            let subject = promotion.label ?? promotion.words?.headline
            let isEnding = promotion.tellsEnd && now >= endingAt(promotion)
            let reset = promotion.words?.resetKey(account: account)
            // By any row of the account: an offer given another start is a new
            // row. One that began after the other's end is another offer, even
            // in the same words.
            let isDismissed = ledger.notices.contains {
                $0.profileIDOrDefault == profileID && $0.hasDismissed(reset: reset)
                    && promotion.startsAt < $0.expiresAt ?? .distantFuture
            }
            if ledger.notice(id: on) != nil {
                changed = ledger.update(id: on) {
                    $0.expiresAt = promotion.endsAt
                    $0.subject = subject
                    guard let words = promotion.words else { return }
                    // Waved away before its sentence was known (an app from
                    // before 2026-12-25, or a sentence added later): told
                    // again, once. What it says may be all there is about
                    // something free, and nobody has seen it.
                    if $0.words == nil {
                        $0.dismissedAt = nil
                        $0.seenAt = nil
                    }
                    $0.tell(reset: reset, isDismissed: isDismissed, now: now)
                    $0.words = words
                } || changed
            } else if !isEnding || promotion.words != nil {
                // First seen this late, an offer gets the one notice that
                // matters, and its sentence if it has one.
                changed = ledger.record(
                    Notice(
                        id: on, kind: Notice.Kind.promotion.rawValue, occurredAt: promotion.startsAt,
                        seenAt: isDismissed ? now : nil, dismissedAt: isDismissed ? now : nil,
                        recordedAt: now, subject: subject, profileID: profileID,
                        expiresAt: promotion.endsAt, words: promotion.words, resetKey: reset),
                    now: now) || changed
            }
            if isEnding, isRecent {
                changed = ledger.record(
                    Notice(
                        id: ending, kind: Notice.Kind.promotionEnding.rawValue,
                        occurredAt: endingAt(promotion),
                        recordedAt: now, subject: subject, profileID: profileID,
                        expiresAt: promotion.endsAt),
                    now: now) || changed
            }
        }
        guard isRecent else { return changed }
        // Withdrawn, or given another end: what the row says is wrong now.
        for notice in ledger.notices
        where notice.isPromotion && notice.isPending && !notice.hasExpired(at: now)
            && notice.profileIDOrDefault == profileID && !current.contains(notice.id) {
            changed = ledger.update(id: notice.id) { $0.withdraw(at: now) } || changed
        }
        return changed
    }
}

/// An announced reset stays up until a person waves it away, and then it stays
/// away. Having been SEEN decides nothing: a terminal left open on a desk sees
/// everything.
extension Notice {
    fileprivate func hasDismissed(reset: String?) -> Bool {
        guard let reset else { return false }
        return dismissedResets?.contains(reset) == true || (resetKey == reset && isWavedAway)
    }

    /// Off the list without anybody's click, which `isWavedAway` tells apart
    /// by the missing `seenAt`.
    fileprivate mutating func withdraw(at now: Date) {
        dismissedAt = now
        seenAt = nil
    }

    /// The row moves on to what the record announces now.
    fileprivate mutating func tell(reset: String?, isDismissed: Bool, now: Date) {
        if let old = resetKey, old != reset, isWavedAway, dismissedResets?.contains(old) != true {
            dismissedResets = (dismissedResets ?? []) + [old]
        }
        if reset != nil {
            if isDismissed {
                dismissedAt = dismissedAt ?? now
                seenAt = seenAt ?? now
            } else if resetKey != reset || !isPending {
                dismissedAt = nil
                seenAt = nil
            }
        }
        if resetKey != reset {
            resetSince = reset == nil ? nil : now
            listVerdict = nil
        }
        resetKey = reset
    }
}
