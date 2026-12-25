import SwiftUI
import UsageCore

/// One account's switch for its saved limit resets (spec §10 amendment
/// 2026-12-25). What it does and what it risks stands beside it always, not
/// only until it is on; what a person misses without it, while it is off.
struct SavedResetsSetting: View {
    let words: SavedResetsWords
    /// The switch shows what the host really does, for whoever is signed in.
    let status: SavedResetsStatus
    /// Nobody signed in: there is nobody to turn it on for.
    let canTurnOn: Bool
    /// The person's switch is on. Beside a status that says off, it is on for
    /// a sign-in that isn't there now.
    let isStillOn: Bool
    /// Its agent is in the menu bar and the panel.
    let isShown: Bool
    var desk: AlertDesk
    /// Returns whether the click was saved.
    let onChange: (Bool) -> Bool
    /// A click the host hasn't published yet.
    @State private var clicked: Bool?

    private var isOn: Bool { clicked ?? (status.stateValue != .off) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Show saved resets", isOn: Binding(
                get: { isOn },
                set: {
                    clicked = onChange($0) ? $0 : nil
                }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!isOn && !canTurnOn)
            note(words.consent)
            if isOn {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    infoRow("Saved resets", stateLine(at: context.date))
                }
            } else {
                note(words.withoutIt)
                // The switch above can't end that: it speaks for whoever is
                // signed in now.
                if isStillOn, clicked == nil {
                    HStack(alignment: .firstTextBaseline) {
                        note("It's still on for the sign-in you turned it on for. Reminders already set for that one still come.")
                        Spacer(minLength: 12)
                        Button("Turn Off") { _ = onChange(false) }
                    }
                }
            }
            if let missing = AlertsPhrasing.missing(
                forRemindersWith: isOn, alertsOn: desk.isOn, permission: desk.permission,
                isShown: isShown, app: AppIdentity.displayName) {
                note(missing)
            }
        }
        .task { if desk.isOn { await desk.readPermission() } }
        .onChange(of: status) { clicked = nil }
    }

    private func stateLine(at now: Date) -> String {
        if let problem = status.problem {
            return [problem.caption, problem.nextTryCaption].compactMap(\.self).joined(separator: " · ")
        }
        if let wait = status.waitLine(at: now) { return wait }
        guard let checkedAt = status.checkedAt else { return SavedResetsStatus.notChecked }
        let groups = status.groups(at: now)
        let held = groups.isEmpty ? "None" : groups.map(\.inASentence).joined(separator: "; ")
        return "\(held) · checked \(UsageFormatting.updatedStamp(checkedAt, now: now))"
    }
}
