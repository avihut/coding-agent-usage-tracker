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
        let states: [(String, AlertDesk, (() -> Void)?)] = [
            ("off", AlertDesk(pictured: false), nil),
            ("on", AlertDesk(pictured: true, permission: .allowed), nil),
            ("refused", AlertDesk(pictured: true, permission: .refused), nil),
            ("not-asked", AlertDesk(pictured: true, permission: .notAsked), nil),
            ("no-login", AlertDesk(pictured: true, permission: .allowed), {}),
        ]
        return states.flatMap { state, desk, openAtLogin in
            [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)].map { mode, appearance in
                let host = NSHostingController(
                    rootView: AlertsCard(desk: desk, announcer: announcer, onOpenAtLogin: openAtLogin)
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
