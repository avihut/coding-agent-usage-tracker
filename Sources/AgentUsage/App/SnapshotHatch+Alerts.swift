import AppKit
import SwiftUI
import UsageCore

@MainActor
extension AppDelegate {
    /// Settings → General → Alerts in each of its states, as
    /// `alerts-<state>-<dark|light>.png`, from desks that can't send. Hosted
    /// like the panel, because ImageRenderer draws a placeholder where a
    /// switch goes.
    static func stageAlertsSnapshots(registry: ProviderRegistry) -> [(name: String, window: NSWindow)] {
        guard let announcer = registry.providers.lazy.compactMap(\.announcer).first else { return [] }
        let on = AlertDesk(pictured: true, permission: .allowed)
        let off = AlertDesk(pictured: false)
        // Invented accounts: a picture reads nobody's switches.
        let mixed = [ResetWatch(name: "Client work", state: .on), ResetWatch(name: "personal", state: .off)]
        let one = [ResetWatch(name: nil, state: .on)], none = [ResetWatch(name: nil, state: .off)]
        func card(_ desk: AlertDesk, _ watches: [ResetWatch], _ openAtLogin: (() -> Void)? = nil) -> AnyView {
            AnyView(AlertsCard(
                desk: desk, announcer: announcer, watches: watches, onOpenAccounts: {}, onOpenAtLogin: openAtLogin))
        }
        var states: [(String, AnyView)] = [
            ("off", card(off, none)),
            ("on", card(on, none)),
            ("refused", card(AlertDesk(pictured: true, permission: .refused), one)),
            ("not-asked", card(AlertDesk(pictured: true, permission: .notAsked), none)),
            ("no-login", card(on, mixed, {})),
            ("mixed", card(on, mixed)),
            ("mixed-off", card(off, mixed)),
            ("one-account", card(on, one)),
            ("unread", card(on, [ResetWatch(name: nil, state: .unread)])),
            ("unshown", card(on, [ResetWatch(name: nil, state: .unshown)])),
            ("no-list", card(on, [ResetWatch(name: nil, state: .unlisted)])),
            ("signed-out", card(on, [ResetWatch(
                name: nil, state: .unread,
                problem: "saved resets haven't been checked since 18:10. The sign-in ran out. Open Claude"
                    + " Code to renew it. Until that changes, you may not hear of a new one.")])),
            ("no-account", card(on, [])),
            ("mixed-unread", card(on, mixed + [ResetWatch(name: "research", state: .unread)])),
        ]
        if let words = registry.providers.lazy.compactMap(\.savedResets?.words).first {
            let waiting = SavedResetsStatus(state: .waiting)
            let turnedOff = SavedResetsStatus(state: .off, offBecause: .turnedOff)
            let unread = SavedResetsStatus(state: .off, offBecause: .notShown)
            for (name, status, desk, isStillOn, isShown) in [
                ("switch-on", waiting, off, true, true), ("switch-off", turnedOff, off, false, true),
                ("switch-on-refused", waiting, AlertDesk(pictured: true, permission: .refused), true, true),
                ("switch-on-alerts-on", waiting, on, true, true), ("switch-other-sign-in", unread, on, true, true),
                ("switch-not-shown", unread, off, false, true), ("switch-hidden", unread, on, false, false),
            ] {
                states.append((name, AnyView(SettingsCard("Client work") {
                    SavedResetsSetting(
                        words: words, status: status, canTurnOn: true,
                        isStillOn: isStillOn, isShown: isShown, desk: desk,
                        onChange: { _ in false }, onEndEarlier: {}, onShowNotice: {})
                })))
            }
        }
        return states.flatMap { state, view in
            [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)].map { mode, appearance in
                let host = NSHostingController(
                    rootView: view
                        .padding(20)
                        .frame(width: 560)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(Color(nsColor: .windowBackgroundColor)))
                host.sizingOptions = .preferredContentSize
                let window = NSWindow(
                    contentRect: NSRect(x: -20_000, y: -20_000, width: 560, height: 300),
                    styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.contentViewController = host
                window.orderFrontRegardless()
                return ("alerts-\(state)-\(mode).png", window)
            }
        }
    }
}
