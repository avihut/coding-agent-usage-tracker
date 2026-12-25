import Foundation

/// An account whose saved resets this app can ask for, as the settings name
/// it.
public struct ResetWatch: Sendable, Equatable {
    /// `ProfileFacts.privateName`.
    public let name: String?
    /// "Show saved resets".
    public let isOn: Bool

    public init(name: String?, isOn: Bool) {
        self.name = name
        self.isOn = isOn
    }
}

/// What the settings promise. A reminder needs three yeses (the account's
/// "Show saved resets", "Send alerts" and macOS's), so no sentence here may
/// promise one that isn't coming.
public enum AlertsPhrasing {
    public struct Line: Sendable, Equatable {
        public let text: String
        /// About accounts whose switch is on.
        public let isOn: Bool
    }

    /// One line for the accounts with the switch on, one for those without.
    /// They are named only when there are both.
    public static func lines(
        for watches: [ResetWatch], announcer: String, app: String, isSending: Bool
    ) -> [Line] {
        let on = watches.filter(\.isOn), off = watches.filter { !$0.isOn }
        let isMixed = !on.isEmpty && !off.isEmpty
        var lines: [Line] = []
        if !on.isEmpty {
            let what = "you hear of each new reset, and again 3 days, 1 day and 3 hours before it ends. These reminders come even while \(app) is closed."
            lines.append(Line(
                text: sentence(
                    isSending ? what : "with alerts on and allowed by macOS, \(what)", about: isMixed ? on : []),
                isOn: true))
        }
        if !off.isEmpty || watches.isEmpty {
            lines.append(Line(
                text: sentence(
                    "only resets \(announcer) announces. No reminder comes before a saved reset ends.",
                    about: isMixed ? off : []),
                isOn: false))
        }
        return lines
    }

    /// Beside an account's own switch: what else a reminder needs. Nil when
    /// nothing is missing.
    public static func missing(
        forRemindersWith isOn: Bool, alertsOn: Bool, permission: AlertPermission, app: String
    ) -> String? {
        guard alertsOn else {
            return isOn
                ? "To be reminded before one ends, turn on “Send alerts” in General."
                : "A reminder also needs “Send alerts” in General."
        }
        guard permission == .refused || permission == .notAsked else { return nil }
        return isOn
            ? "macOS doesn't let \(app) remind you yet. See Alerts in General."
            : "A reminder also needs macOS's permission. See Alerts in General."
    }

    private static func sentence(_ text: String, about watches: [ResetWatch]) -> String {
        var names = watches.compactMap(\.name)
        let unnamed = watches.count - names.count
        if unnamed > 0 {
            names.append(unnamed == 1 ? "the account without a nickname" : "\(unnamed) accounts without a nickname")
        }
        let whole = names.isEmpty
            ? text
            : "\(names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))): \(text)"
        return whole.prefix(1).uppercased() + whole.dropFirst()
    }
}
