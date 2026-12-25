import Foundation

/// An account whose saved resets this app can ask for, as the settings name
/// it.
public struct ResetWatch: Sendable, Equatable {
    public enum State: Sendable, Equatable, CaseIterable {
        case on
        /// On, and nobody can say what the account has: the list can't be
        /// checked, or somebody else is signed in.
        case unread
        case off
    }

    /// `ProfileFacts.privateName`.
    public let name: String?
    public let state: State

    public init(name: String?, state: State) {
        self.name = name
        self.state = state
    }

    /// `isOn` is the person's "Show saved resets", `list` what the digest says.
    /// Waiting for the first answer is on; a digest without the field comes
    /// from an engine that can't ask.
    public init(name: String?, isOn: Bool, list: SavedResetsStatus?) {
        let isRead = list?.stateValue == .known || list?.stateValue == .waiting
        self.init(name: name, state: isOn ? (isRead ? .on : .unread) : .off)
    }
}

/// What the settings promise. A reminder needs three yeses (the account's
/// "Show saved resets", "Send alerts" and macOS's), so no sentence here may
/// promise one that isn't coming.
public enum AlertsPhrasing {
    public struct Line: Sendable, Equatable {
        public let text: String
        public let state: ResetWatch.State
    }

    /// One line for the accounts of each state, named only when there are
    /// several lines. Without any, its agent is hidden or nothing of it is
    /// metered, and then announced resets aren't told either.
    public static func lines(
        for watches: [ResetWatch], announcer: String, app: String, isSending: Bool
    ) -> [Line] {
        guard !watches.isEmpty else {
            return [Line(text: "No \(announcer) account is shown right now, so nothing is told.", state: .off)]
        }
        let states = ResetWatch.State.allCases.filter { state in watches.contains { $0.state == state } }
        return states.map { state in
            let what = switch state {
            case .on:
                (isSending ? "" : "with alerts on and allowed by macOS, ")
                    + "you hear of each new reset, and again 3 days, 1 day and 3 hours before it ends."
                    + " A reminder due at night comes the evening before."
                    + " Once \(app) has told you of a reset, its reminders come even while the app is closed."
            // Not "no reminder": what macOS holds already still comes.
            case .unread: "saved resets can't be checked, so you may not hear of a new one."
            case .off: "only resets \(announcer) announces. No reminder comes before a saved reset ends."
            }
            return Line(
                text: sentence(what, about: states.count > 1 ? watches.filter { $0.state == state } : []),
                state: state)
        }
    }

    /// Beside an account's own switch: what else a reminder needs. Nil when
    /// nothing is missing.
    public static func missing(
        forRemindersWith isOn: Bool, alertsOn: Bool, permission: AlertPermission, isShown: Bool, app: String
    ) -> String? {
        guard isShown else {
            return "No alert or reminder comes while this agent is hidden. See Harnesses in General."
        }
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
        let nicknames = watches.compactMap(\.name)
        let unnamed = watches.count - nicknames.count
        let names = nicknames + (unnamed == 0 ? [] : [
            unnamed == 1 ? "the account without a nickname" : "\(unnamed) accounts without a nickname",
        ])
        let whole = names.isEmpty
            ? text
            : "\(names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))): \(text)"
        // A nickname stays as the person wrote it.
        return nicknames.isEmpty ? whole.prefix(1).uppercased() + whole.dropFirst() : whole
    }
}
