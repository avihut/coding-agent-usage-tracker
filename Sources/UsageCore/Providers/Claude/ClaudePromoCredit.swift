import Foundation

extension MeterBuilder {
    /// Nil unless the account has a credit it can use: a limit above zero,
    /// not locked, and an amount left that was reported or follows from the
    /// amount used. A limit alone says nothing about what's left, so it
    /// shows nothing rather than a guess.
    public static func promoCredit(from response: UsageResponse) -> PromoCredit? {
        guard let block = response.promoCredit, !block.isLocked,
              let limit = block.limitDollars, limit > 0,
              let remaining = block.remainingDollars ?? block.usedDollars.map({ limit - $0 })
        else { return nil }
        return PromoCredit(remaining: max(0, remaining), limit: limit, endsAt: block.endsAt)
    }
}
