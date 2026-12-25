import SwiftUI
import UsageCore

/// One account's switch for its saved limit resets (spec §10), on from the
/// start. What it does, what it risks and what a person misses without it stand
/// beside it always.
struct SavedResetsSetting: View {
    let words: SavedResetsWords
    /// The switch shows what the host really does, for whoever is signed in.
    let status: SavedResetsStatus
    /// Nobody signed in: there is nobody to turn it on for.
    let canTurnOn: Bool
    /// It is on for an earlier sign-in of this folder, whose reminders come.
    let isStillOn: Bool
    /// Its agent is in the menu bar and the panel.
    let isShown: Bool
    var desk: AlertDesk
    /// Returns whether the click was saved.
    let onChange: (Bool) -> Bool
    let onEndEarlier: () -> Void
    let onShowNotice: () -> Void
    /// A click the host hasn't published yet.
    @State private var clicked: Bool?

    private var isOn: Bool { clicked ?? (status.stateValue != .off || isUnread) }
    /// On, and nothing is asked: nobody was shown the notice.
    private var isUnread: Bool { clicked == nil && status.offReason == .notShown }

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
            note(words.consent + (isUnread
                    ? " This starts on, but nothing is asked before you have seen the notice about it." : ""))
            note(words.withoutIt)
            if isUnread {
                infoRow("Saved resets", status.offCaption ?? SavedResetsStatus.notChecked)
                HStack {
                    Spacer()
                    // A hidden agent has no place in the panel.
                    if isShown {
                        Button("Show Notice", action: onShowNotice)
                    } else {
                        note("The panel shows the notice once this agent isn't hidden any more.")
                    }
                }
            } else if isOn {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    infoRow("Saved resets", stateLine(at: context.date))
                }
            }
            // The switch above can't end that: it speaks for whoever is signed
            // in now.
            if isStillOn, clicked == nil, status.stateValue == .off {
                HStack(alignment: .firstTextBaseline) {
                    note("It's still on for an earlier sign-in here. Reminders already set for that one still come.")
                    Spacer(minLength: 12)
                    Button("Turn Off", action: onEndEarlier)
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
