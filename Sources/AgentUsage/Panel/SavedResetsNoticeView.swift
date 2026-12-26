import SwiftUI
import UsageCore

/// The notice that saved resets are on (spec §10), first in the panel and
/// never shortened: until it was shown whole, nothing is asked for. "Shown" is
/// `PanelPresence`'s to say, and "OK" waits for that; "Turn Off" never waits.
struct SavedResetsNoticeView: View {
    let notice: SavedResetsNotice
    var style: HarnessStyle = .bundled
    var presence: PanelPresence?
    /// Something else is in front of it.
    var isCovered = false
    /// The panel's own name for an account without a private one.
    var label: (SavedResetsNotice.Account) -> String = { _ in "This account" }
    var onShown: ([String]) -> Void = { _ in }
    var onTurnOff: ([String]) -> Void = { _ in }
    var onOK: (SavedResetsNotice) -> Void = { _ in }

    @State private var isWhole = false
    @State private var wasShown = false
    /// Always in a picture, where nobody has to have read it.
    private var canBeOK: Bool { wasShown || notice.unshown.isEmpty || presence == nil }

    /// What the watch below goes by; another value starts it anew.
    private struct Watch: Equatable {
        let isNeeded: Bool
        let isCovered: Bool
        let unshown: [String]
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(style.accentColor)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: notice.title)
                    .font(.caption.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: notice.text)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                buttons.padding(.top, 5)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .background(style.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(style.accentColor.opacity(0.3), lineWidth: 0.5))
        .onGeometryChange(for: Bool.self) { view in
            guard let visible = view.bounds(of: .scrollView) else { return false }
            return NoticeShowing.isWhole(CGRect(origin: .zero, size: view.size), in: visible)
        } action: { isWhole = $0 }
        .task(id: Watch(
            isNeeded: presence?.isOpen == true && !notice.unshown.isEmpty, isCovered: isCovered,
            unshown: notice.unshown)) { await watch() }
    }

    /// With one account its buttons need no name beside them.
    @ViewBuilder private var buttons: some View {
        if notice.accounts.count == 1 {
            HStack(spacing: 6) {
                Button("Turn Off") { onTurnOff(notice.accounts.map(\.owner)) }
                Button("OK") { onOK(notice) }.disabled(!canBeOK)
                Spacer(minLength: 0)
            }
            .controlSize(.small)
        } else {
            VStack(alignment: .trailing, spacing: 5) {
                ForEach(notice.accounts) { account in
                    let name = account.name ?? label(account)
                    HStack {
                        Text(verbatim: name).font(.caption.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 8)
                        Button("Turn Off") { onTurnOff([account.owner]) }
                            .accessibilityLabel("Turn off saved resets for \(name)")
                    }
                }
                Button("OK") { onOK(notice) }.disabled(!canBeOK)
            }
            .controlSize(.small)
        }
    }

    private func watch() async {
        guard let presence, presence.isOpen, !notice.unshown.isEmpty else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(NoticeShowing.step))
            guard !Task.isCancelled, presence.hasShown(notice.id, isWhole: isWhole && !isCovered)
            else { continue }
            wasShown = true
            onShown(notice.unshown)
            // Whoever hosts answers with the next digest, or not at all.
            try? await Task.sleep(for: .seconds(5))
        }
    }
}
