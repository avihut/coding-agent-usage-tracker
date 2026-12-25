import AppKit
import SwiftUI
import UsageCore

/// Settings → General → Alerts: one switch, what it can and can't tell, and
/// what stands in its way.
struct AlertsCard: View {
    var desk: AlertDesk
    /// Whose announcements are told (`UsageProvider.announcer`).
    let announcer: String
    /// The accounts whose saved resets the app can ask for.
    let watches: [ResetWatch]
    /// To their switches.
    let onOpenAccounts: () -> Void
    /// Nil hides the offer: it opens at login already, or can't.
    var onOpenAtLogin: (() -> Void)?

    private var app: String { AppIdentity.displayName }

    private var hasReminders: Bool { watches.contains(where: \.isOn) }
    private var lines: [AlertsPhrasing.Line] {
        AlertsPhrasing.lines(
            for: watches, announcer: announcer, app: app,
            isSending: desk.isOn && desk.permission == .allowed)
    }
    private var whenTold: String {
        hasReminders
            ? "New resets are told while \(app) is open, otherwise the next time you open it."
            : "You're told while \(app) is open, otherwise the next time you open it, if the offer is still on."
    }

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
            // On, and macOS has no answer: its question is still open, or it
            // forgot (a rebuilt app can be a new one to it). Asking again takes
            // a click, like the first time.
            if desk.isOn, desk.permission == .notAsked {
                row(warning("macOS has no answer from you yet, so nothing is sent.")) {
                    Button("Ask macOS") { Task { await desk.setOn(true) } }
                }
            }
            ForEach(lines, id: \.isOn) { line in
                if line.isOn || watches.isEmpty {
                    note(line.text)
                } else {
                    row(note(line.text)) { Button("Accounts…", action: onOpenAccounts) }
                }
            }
            if !desk.isOn {
                note("When you turn this on, macOS asks once whether \(app) may send notifications. Until then, only the panel tells you.")
            }
            if let onOpenAtLogin {
                row(note("\(whenTold) It doesn't open at login.")) {
                    Button("Open at Login", action: onOpenAtLogin)
                }
            } else {
                note(whenTold)
            }
            if hasReminders {
                note("After you use a reset, a reminder can still come until the app has checked again, once an hour.")
            }
        }
        .task { await desk.readPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await desk.readPermission() }
        }
    }

    private func warning(_ text: String) -> some View {
        // Orange words are too faint on the light card (2:1).
        Label {
            Text(text)
        } icon: {
            Image(systemName: "bell.slash").foregroundStyle(.orange)
        }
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
