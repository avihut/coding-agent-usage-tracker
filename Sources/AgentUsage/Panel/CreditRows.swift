import SwiftUI
import UsageCore

/// The vendor's running promotions, at the top of the account: an offer says
/// how much the limits under it give (user-directed 2026-12-25; before that
/// it closed the list). Nothing at all for an account with none.
struct PromotionRows: View {
    let promotions: [Promotion]
    var now = Date()

    var body: some View {
        // An offer hides at its own end, not at the next refresh.
        let running = promotions.filter { $0.isRunning(at: now) }
        if !running.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(running.enumerated()), id: \.offset) { _, promotion in
                    AccountExtraRow(
                        label: UsageFormatting.promotionText(label: promotion.label),
                        value: UsageFormatting.promotionEndsText(promotion.endsAt))
                }
            }
        }
    }
}

/// What an account has beside its limits, under its meters: the paid
/// credits, then a promotional credit still running. Nothing at all, not
/// even the divider, for an account with none. A new kind of extra is one
/// more row here.
struct CreditRows: View {
    let snapshot: Snapshot
    /// False in the stacked form: nothing else there divides one account
    /// from the next, so a rule above these rows hands them to the account
    /// below.
    var divided = true
    var now = Date()

    private var promo: PromoCredit? {
        snapshot.promoCredit.flatMap { $0.hasEnded(at: now) ? nil : $0 }
    }

    var body: some View {
        if snapshot.spendLine != nil || promo != nil {
            if divided { Divider() }
            VStack(alignment: .leading, spacing: 4) {
                if let spend = snapshot.spendLine {
                    AccountExtraRow(label: "Credits", value: spend.formatted)
                }
                if let promo {
                    AccountExtraRow(label: "Promotional credit", value: promoText(promo))
                }
            }
        }
    }

    private func promoText(_ promo: PromoCredit) -> String {
        [UsageFormatting.creditText(promo), promo.endsAt.map { UsageFormatting.endsText($0, now: now) }]
            .compactMap(\.self).joined(separator: " · ")
    }
}

/// One line about an account that is not a meter: what it is, and its value.
private struct AccountExtraRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.caption.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}
