import SwiftUI
import UsageCore

/// The label an account wears while its sign-in or plan has lapsed —
/// "Payment due", "Signed out", "Sign-in expired" (`UsageError.accountLabel`).
/// An account that can't be used (`blocking`) wears the spent-limit red, so
/// it reads as exhausted rather than merely stale (2026-12-03,
/// user-directed); a stale token only the warning orange — the agent
/// refreshes it on its next run.
struct AccountStandingChip: View {
    let label: String
    var blocking = true

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            // White on the system orange is 2.2:1; black is 9:1 in both modes.
            .foregroundStyle(blocking ? Color.white : Color.black)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(blocking ? Color.red : Color.orange, in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

/// One account's failure, said beside THAT account: the short text, the
/// hint, and — when the way out is a page the provider declares — a link
/// to it. The stacked form gives each account its own under its heading;
/// the focused forms show the focused account's at the top, where its
/// meters follow. Absent while the account reads fine.
struct AccountErrorLines: View {
    let store: UsageStore

    var body: some View {
        if let error = store.state.error {
            VStack(alignment: .leading, spacing: 2) {
                Text(error.shortText(agent: store.provider.agentName))
                    .font(.caption)
                    .foregroundStyle(tone(error))
                if let hint = error.hint(agent: store.provider.agentName) {
                    Text(hint).font(.caption2).foregroundStyle(.secondary)
                }
                if error == .paymentLapsed, let billing = store.provider.links.billing {
                    Button {
                        NSWorkspace.shared.open(billing)
                    } label: {
                        Text("Pay or renew ↗").font(.caption2)
                    }
                    .buttonStyle(.link)
                    .pointerStyle(.link)
                    .help("Open \(billing.host() ?? store.provider.serviceName)")
                }
            }
        }
    }

    /// A wait (`isRetrying`: a busy Mac's probe timeout) is never red; an
    /// account that can't be used always is, numbers or not; any other
    /// failure only when there is nothing to show.
    private func tone(_ error: UsageError) -> AnyShapeStyle {
        if error.isRetrying { return AnyShapeStyle(.secondary) }
        if error.blocksAccount || store.state.snapshot == nil { return AnyShapeStyle(.red) }
        return AnyShapeStyle(.secondary)
    }
}
