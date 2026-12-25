import Foundation

/// The vendor's promotions, off the same read as the sign-in.
extension UsageEngine {
    /// Takes in one look at the agent's record. Returns whether what this
    /// engine publishes changed.
    ///
    /// Three answers with three rules for the record. The DATES are kept
    /// from any record written for this sign-in, however old: the offer ran.
    /// Only a recent one can end an offer by leaving it out. The ROW needs a
    /// recent one. So do the NOTICES, and losing track of the record never
    /// takes one back; an older one still tells an announced reset, because
    /// this app may not have been running when it was written.
    func notePromotions(_ record: AccountRecord, epochs: [AccountEpoch], now: Date) -> Bool {
        let shown = promotions
        promotions = []
        // The first sign-in this app saw may be long older than the app.
        let signedInSince = epochs.count > 1 ? epochs.last?.firstObservedAt : nil
        if let identity = record.identity, state.error?.blocksAccount != true,
           let reading = record.promotions, let writtenAt = reading.writtenAt,
           reading.belongs(toSignInSince: signedInSince) {
            let isRecent = reading.isRecent(at: now)
            // One known only by its sentence says nothing about how the limits
            // count, so the forecast learns from its days as from any other.
            promotionDates.remember(
                reading.promotions.filter { $0.label != nil && $0.startsAt <= writtenAt },
                completeAsOf: isRecent ? writtenAt : nil, now: now)
            let running = reading.promotions.filter { $0.isRunning(at: now) }
            if isRecent { promotions = running }
            let listed = savedResetsAnswer, isStuck = isStuckOnSavedResets(at: now)
            services.notices.mutate {
                let changed = NoticeDetector.apply(
                    promotions: running, isRecent: isRecent, account: identity.key, now: now,
                    into: &$0, profileID: profileID)
                // In one step, or a face would tell a reset loudly and take
                // it back a moment later.
                return NoticeDetector.compare(
                    announcedWith: listed, isStuck: isStuck, now: now, into: &$0,
                    profileID: profileID) || changed
            }
        }
        return !promotions.elementsEqual(shown) { $0.looksLike($1) }
    }

    /// What a face shows now: nothing past its end, nothing for an account
    /// that can't be used.
    public func runningPromotions(now: Date = Date()) -> [Promotion] {
        state.error?.blocksAccount == true ? [] : promotions.filter { $0.isRunning(at: now) }
    }
}
