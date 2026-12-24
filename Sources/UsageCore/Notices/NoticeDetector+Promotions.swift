import Foundation

/// The vendor's promotions as notices: one while an offer is on, one shortly
/// before it ends. Both are quiet (no menu bar dot) and leave by themselves
/// when the offer is over.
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
            let on = Notice.promotionID(profileID: profileID, startsAt: promotion.startsAt)
            let ending = Notice.promotionEndingID(
                profileID: profileID, startsAt: promotion.startsAt, endsAt: promotion.endsAt)
            current.formUnion([on, ending])
            if ledger.notice(id: on) != nil {
                changed = ledger.update(id: on) {
                    $0.expiresAt = promotion.endsAt
                    $0.subject = promotion.label
                } || changed
            }
            // First seen this late, an offer gets the one notice that matters.
            let isEnding = now >= endingAt(promotion)
            changed = ledger.record(
                Notice(
                    id: isEnding ? ending : on,
                    kind: (isEnding ? Notice.Kind.promotionEnding : .promotion).rawValue,
                    occurredAt: isEnding ? endingAt(promotion) : promotion.startsAt,
                    recordedAt: now, subject: promotion.label, profileID: profileID,
                    expiresAt: promotion.endsAt),
                now: now) || changed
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
