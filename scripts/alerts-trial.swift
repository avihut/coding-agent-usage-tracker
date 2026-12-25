import AppKit
import SwiftUI
import UsageCore

/// A small separate program for what only a person can try: macOS's prompt,
/// a refusal, the banner, a Focus, the lock screen, a click, and what a
/// restart repeats.
///
/// It has its own bundle id, folder and settings and an invented account, and
/// starts no engine. scripts/alerts-trial.sh builds it; an agent never runs it.
@main
struct AlertsTrial: App {
    @NSApplicationDelegateAdaptor(TrialDelegate.self) private var delegate

    var body: some Scene {
        Window("Agent Usage Alerts Trial", id: "trial") {
            TrialView(trial: delegate.trial)
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class TrialDelegate: NSObject, NSApplicationDelegate {
    /// Made before launch ends, or a click that started the program is lost.
    let trial = Trial()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Task { await trial.look() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
@Observable
final class Trial {
    private(set) var log: [String] = []
    private(set) var desk = AlertDesk(pictured: false)
    /// Which invented announcement runs now; nil = none.
    private var number: Int? = 1
    private var withdrawn: Int?

    init() {
        let folder = URL.applicationSupportDirectory.appending(path: "io.github.avihut.AlertsTrial")
        // `.standard` is this program's own domain: it has its own bundle id.
        desk = AlertDesk(
            defaults: .standard, fileURL: folder.appending(path: "alerts.json"),
            delivery: AlertSender { [weak self] _ in
                self?.note("Clicked. The app would open the usage page now.")
            })
    }

    func look() async {
        let announced = number.map { number in
            [Announcement(
                key: "trial-\(number)", startsAt: .distantPast,
                words: VendorWords(
                    headline: "An invented announcement, number \(number)",
                    text: "One free reset for everyone, this month only.", source: "Invented"))]
        }
        await desk.look(at: [
            AlertAccount(
                key: "trial", providerID: "trial", agentName: "Claude Code", serviceName: "Claude",
                name: "Client work", announced: announced ?? []),
        ])
    }

    func announce() async {
        number = Int(Date().timeIntervalSince1970)
        await look()
        note("Announced one more. With alerts on, a banner comes.")
    }

    func lookAgain() async {
        await look()
        note("Looked again. Nothing may come twice, also after a restart.")
    }

    func withdraw() async {
        withdrawn = number ?? withdrawn
        number = nil
        await look()
        note("The announcement is gone. So must its alert be from Notification Center.")
    }

    func bringBack() async {
        number = withdrawn ?? number
        await look()
        note("The same announcement is back: in Notification Center, without a banner.")
    }

    private func note(_ text: String) {
        log.insert("\(Date().formatted(date: .omitted, time: .standard))  \(text)", at: 0)
    }
}

struct TrialView: View {
    var trial: Trial

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AlertsCard(desk: trial.desk, announcer: "Anthropic")
            HStack {
                Button("Announce one more") { Task { await trial.announce() } }
                Button("Look again") { Task { await trial.lookAgain() } }
                Button("Withdraw it") { Task { await trial.withdraw() } }
                Button("Bring it back") { Task { await trial.bringBack() } }
            }
            Text("Everything here is invented.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(trial.log.prefix(8).joined(separator: "\n"))
                .font(.caption.monospaced())
                .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
        }
        .padding(20)
        .frame(width: 620)
    }
}
