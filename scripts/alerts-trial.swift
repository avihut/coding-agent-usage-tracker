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
    /// The end of the invented saved reset, kept over a restart: 0 once it is
    /// used up, nil before there ever was one.
    private var end: Double? {
        get { UserDefaults.standard.object(forKey: "end") as? Double }
        set { UserDefaults.standard.set(newValue, forKey: "end") }
    }

    init() {
        let folder = URL.applicationSupportDirectory.appending(path: "io.github.avihut.AlertsTrial")
        // `.standard` is this program's own domain: it has its own bundle id.
        desk = AlertDesk(
            defaults: .standard, fileURL: folder.appending(path: "alerts.json"),
            delivery: AlertSender { [weak self] _ in
                self?.note("Clicked. The app would open the usage page now.")
            })
    }

    /// Three hours before the end is the last reminder, and it comes at night
    /// too.
    func remind() async {
        end = Date().addingTimeInterval(3 * 3600 + 120).timeIntervalSinceReferenceDate
        await look()
        note("One reset. Told now, and again in two minutes: quit, sleep or restart meanwhile.")
    }

    func useUp() async {
        end = 0
        await look()
        note("It is used up. Its alert is gone, and no reminder may come.")
    }

    /// What the app reads from its digest.
    private var saved: SavedResetsStatus? {
        guard let end else { return nil }
        let group = end == 0 ? nil : try? JSONDecoder().decode(SavedResetGroup.self, from: Data("""
            {"kind": "weekly", "name": "weekly reset", "count": 1, "availability": "now",
             "endsAt": \(end), "effect": "clears your weekly limit", "caption": "", "shortCaption": ""}
            """.utf8))
        return SavedResetsStatus(state: .known, groups: [group].compactMap(\.self), checkedAt: Date(), owner: "trial")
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
                name: "Client work", announced: announced ?? [], saved: saved, asksForSaved: true),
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
            AlertsCard(
                desk: trial.desk, announcer: "Anthropic", watches: [ResetWatch(name: nil, state: .on)],
                onOpenAccounts: {})
            HStack {
                Button("Announce one more") { Task { await trial.announce() } }
                Button("Look again") { Task { await trial.lookAgain() } }
                Button("Withdraw it") { Task { await trial.withdraw() } }
                Button("Bring it back") { Task { await trial.bringBack() } }
            }
            HStack {
                Button("Remind me in 2 minutes") { Task { await trial.remind() } }
                Button("Use it up") { Task { await trial.useUp() } }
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
