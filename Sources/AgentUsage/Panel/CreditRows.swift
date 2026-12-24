import SwiftUI
import UsageCore

/// What an account has beside its limits, under its meters: the paid
/// credits, a promotional credit still running, then the vendor's running
/// promotions. Nothing at all, not even the divider, for an account with
/// none. A new kind of extra is one more `row` here.
struct CreditRows: View {
    let snapshot: Snapshot
    var promotions: [Promotion] = []
    /// False in the stacked form: nothing else there divides one account
    /// from the next, so a rule above these rows hands them to the account
    /// below.
    var divided = true
    var now = Date()

    private var promo: PromoCredit? {
        snapshot.promoCredit.flatMap { $0.hasEnded(at: now) ? nil : $0 }
    }

    var body: some View {
        // An offer hides at its own end, not at the next refresh.
        let running = promotions.filter { $0.isRunning(at: now) }
        if snapshot.spendLine != nil || promo != nil || !running.isEmpty {
            if divided { Divider() }
            VStack(alignment: .leading, spacing: 4) {
                if let spend = snapshot.spendLine {
                    row("Credits", spend.formatted)
                }
                if let promo {
                    row("Promotional credit", promoText(promo))
                }
                ForEach(Array(running.enumerated()), id: \.offset) { _, promotion in
                    row(
                        UsageFormatting.promotionText(label: promotion.label),
                        UsageFormatting.promotionEndsText(promotion.endsAt))
                }
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.caption.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    private func promoText(_ promo: PromoCredit) -> String {
        [UsageFormatting.creditText(promo), promo.endsAt.map { UsageFormatting.endsText($0, now: now) }]
            .compactMap(\.self).joined(separator: " · ")
    }
}
