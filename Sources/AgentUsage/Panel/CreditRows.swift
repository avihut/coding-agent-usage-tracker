import SwiftUI
import UsageCore

/// What an account has beside its limits, under its meters: the paid
/// credits, then a promotional credit still running. Nothing at all, not
/// even the divider, for an account with neither. A new kind of extra is
/// one more `row` here.
struct CreditRows: View {
    let snapshot: Snapshot
    var now = Date()

    private var promo: PromoCredit? {
        snapshot.promoCredit.flatMap { $0.hasEnded(at: now) ? nil : $0 }
    }

    var body: some View {
        if snapshot.spendLine != nil || promo != nil {
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                if let spend = snapshot.spendLine {
                    row("Credits", spend.formatted)
                }
                if let promo {
                    row("Promotional credit", promoText(promo))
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
