import AppKit
import SwiftUI
import UsageCore

/// Settings → General → Alerts: one switch, what it can and can't tell, and
/// what stands in its way.
struct AlertsCard: View {
    var desk: AlertDesk
    /// Whose announcements are told (`UsageProvider.announcer`).
    let announcer: String
    /// Nil hides the offer: it opens at login already, or can't.
    var onOpenAtLogin: (() -> Void)?

    private var app: String { AppIdentity.displayName }

    var body: some View {
        SettingsCard("Alerts") {
            Toggle(
                "Send alerts",
                isOn: Binding(get: { desk.isOn }, set: { on in Task { await desk.setOn(on) } }))
                .toggleStyle(.switch)
                .controlSize(.small)
            if desk.isOn, desk.permission == .refused {
                row(warning("macOS doesn't let \(app) send notifications.")) {
                    Button("System Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            // On, and macOS has no answer: it forgot (a rebuilt app can be a
            // new one to it). Asking again takes a click, like the first time.
            if desk.isOn, desk.permission == .notAsked {
                row(warning("macOS hasn't been asked yet, so nothing is sent.")) {
                    Button("Ask macOS") { Task { await desk.setOn(true) } }
                }
            }
            note("Only resets \(announcer) announces. The app can't see which resets you have or when they end, so no reminder comes before one ends.")
            if !desk.isOn {
                note("When you turn this on, macOS asks once whether \(app) may send notifications. Until then, only the panel tells you.")
            }
            if let onOpenAtLogin {
                row(note("You're told while \(app) is open, otherwise the next time you open it. It doesn't open at login.")) {
                    Button("Open at Login", action: onOpenAtLogin)
                }
            } else {
                note("You're told while \(app) is open, otherwise the next time you open it.")
            }
        }
        .task { await desk.readPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await desk.readPermission() }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "bell.slash")
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ text: some View, @ViewBuilder button: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline) {
            text
            Spacer(minLength: 12)
            button()
        }
    }
}
