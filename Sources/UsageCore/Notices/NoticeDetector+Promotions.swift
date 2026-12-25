import Foundation

/// The vendor's promotions as notices: one while an offer is on, one shortly
/// before it ends. Both are quiet (no menu bar dot) and leave by themselves
/// when the offer is over. The first carries the vendor's own sentence; the
/// second never does, because its date is the end of the amount alone.
extension NoticeDetector {
    /// How long before its end an offer is "about to end": a day, or the
    /// last quarter of one shorter than four days.
    static func endingAt(_ promotion: Promotion) -> Date {
        let length = promotion.endsAt.timeIntervalSince(promotion.startsAt)
        return promotion.endsAt.addingTimeInterval(-min(86400, length / 4))
    }

    /// Applies what a record we TRUST says about one account's offers. Not
    /// to be called with one that can't be trusted: "we don't know" takes
    /// nothing back, so an old record never retires a notice only for the
    /// next fresh one to announce it again. Returns whether the ledger
    /// changed.
    @discardableResult
    public static func apply(
        promotions: [Promotion], now: Date, into ledger: inout NoticeLedger,
        profileID: String = StorageScope.defaultProfileID
    ) -> Bool {
        var changed = false
        var current: Set<String> = []
        for promotion in promotions where promotion.isRunning(at: now) {
            let on = promotion.label == nil
                ? Notice.announcementID(
                    profileID: profileID, startsAt: promotion.startsAt, endsAt: promotion.endsAt)
                : Notice.promotionID(profileID: profileID, startsAt: promotion.startsAt)
            let ending = Notice.promotionEndingID(
                profileID: profileID, startsAt: promotion.startsAt, endsAt: promotion.endsAt)
            current.formUnion([on, ending])
            // A version from before promotions titles the row with this.
            let subject = promotion.label ?? promotion.words?.headline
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
                    $0.words = words
                } || changed
            }
            let isEnding = promotion.tellsEnd && now >= endingAt(promotion)
            // First seen this late, an offer gets the one notice that
            // matters, and its sentence if it has one.
            if !isEnding || promotion.words != nil {
                changed = ledger.record(
                    Notice(
                        id: on, kind: Notice.Kind.promotion.rawValue, occurredAt: promotion.startsAt,
                        recordedAt: now, subject: subject, profileID: profileID,
                        expiresAt: promotion.endsAt, words: promotion.words),
                    now: now) || changed
            }
            if isEnding {
                changed = ledger.record(
                    Notice(
                        id: ending, kind: Notice.Kind.promotionEnding.rawValue,
                        occurredAt: endingAt(promotion),
                        recordedAt: now, subject: subject, profileID: profileID,
                        expiresAt: promotion.endsAt),
                    now: now) || changed
            }
        }
        // Withdrawn, or given another end: what the row says is wrong now.
        for notice in ledger.notices
        where notice.isPromotion && notice.isPending && !notice.hasExpired(at: now)
            && notice.profileIDOrDefault == profileID && !current.contains(notice.id) {
            changed = ledger.update(id: notice.id) { $0.dismissedAt = now } || changed
        }
        return changed
    }
}
