import SwiftUI
import UsageCore

/// The vendor's running promotions, at the top of the account: an offer says
/// how much the limits under it give (user-directed 2026-12-25; before that
/// it closed the list). Nothing at all for an account with none.
struct PromotionRows: View {
    let promotions: [Promotion]
    var now = Date()
    /// For a picture of the sentence.
    var opened = false
    /// A click on the sentence: the provider's own usage page.
    var onOpen: (() -> Void)?

    var body: some View {
        // An offer hides at its own end, not at the next refresh.
        let running = promotions.filter { $0.isRunning(at: now) }
        if !running.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(running.enumerated()), id: \.offset) { _, promotion in
                    PromotionRow(promotion: promotion, isOpen: opened, onOpen: onOpen)
                }
            }
        }
    }
}

/// One offer. Where the vendor wrote a sentence about it, an arrow opens that
/// sentence under the line, whatever became of the notice that carried it.
private struct PromotionRow: View {
    let promotion: Promotion
    @State var isOpen: Bool
    let onOpen: (() -> Void)?

    var body: some View {
        // The date is the end of the amount named beside it, nothing else's.
        let ends = promotion.tellsEnd ? UsageFormatting.promotionEndsText(promotion.endsAt) : ""
        if let words = promotion.words {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Button { isOpen.toggle() } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: promotion.caption).font(.caption)
                                .multilineTextAlignment(.leading)
                                .lineLimit(isOpen ? nil : 1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                                .rotationEffect(.degrees(isOpen ? 90 : 0))
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help(isOpen ? "Hide the announcement" : "Show the announcement")
                    // The line is one thing to say, as it is without an arrow.
                    .accessibilityValue(ends)
                    .accessibilityHint(isOpen ? "Hides the announcement" : "Shows the announcement")
                    Spacer()
                    Text(ends).font(.caption.monospacedDigit()).accessibilityHidden(true)
                }
                if isOpen {
                    VStack(alignment: .leading, spacing: 3) {
                        // On a line without a label the headline is the line.
                        if promotion.label != nil {
                            Text(verbatim: words.headline).font(.caption2.weight(.semibold))
                        }
                        VendorWordsText(words: words)
                        Text(verbatim: words.source).font(.caption2).foregroundStyle(.tertiary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                    .onTapGesture { onOpen?() }
                    .pointerStyle(onOpen == nil ? .default : .link)
                    .help(onOpen == nil ? "" : "Open")
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(onOpen == nil ? [] : .isLink)
                    .accessibilityAction { onOpen?() }
                }
            }
        } else {
            AccountExtraRow(label: promotion.caption, value: ends)
        }
    }
}

/// A vendor's sentence, in quotes and never as Markdown or a link.
struct VendorWordsText: View {
    let words: VendorWords

    var body: some View {
        if let text = words.text {
            Text(verbatim: "“\(text)”")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
