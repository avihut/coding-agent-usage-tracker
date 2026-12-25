import Foundation

/// An account whose saved resets this app can ask for, as the settings name
/// it.
public struct ResetWatch: Sendable, Equatable {
    public enum State: Sendable, Equatable, CaseIterable {
        case on
        /// On, and nobody can say what the account has: the list can't be
        /// checked, or somebody else is signed in.
        case unread
        /// The vendor gives this account no list: an answer and no fault.
        case unlisted
        /// Nobody was shown the notice that they are on, so nothing is asked.
        case unshown
        case off
    }

    /// `ProfileFacts.privateName`.
    public let name: String?
    public let state: State
    /// In `unread`, when it was last checked and why it isn't now, as far as
    /// that is known. In `off`, that it is still on for an earlier sign-in.
    public let problem: String?

    public init(name: String?, state: State, problem: String? = nil) {
        self.name = name
        self.state = state
        self.problem = problem
    }

    /// `isOn` is the person's "Show saved resets", `list` what the digest says.
    /// Waiting for the first answer is on; a digest without the field comes
    /// from an engine that can't ask. A list that is still good for a while
    /// but can't be renewed promises nothing: a new reset wouldn't be seen.
    public init(
        name: String?, isOn: Bool, list: SavedResetsStatus?, now: Date, calendar: Calendar = .current,
        locale: Locale = .current
    ) {
        let isRead = list?.stateValue == .known || list?.stateValue == .waiting
        if list?.offReason == .notShown {
            // Whoever is signed in now, also where an earlier sign-in is still on.
            self.init(name: name, state: .unshown)
        } else if !isOn {
            self.init(name: name, state: .off)
        } else if list?.offReason == .turnedOff {
            self.init(
                name: name, state: .off,
                problem: "only announced resets: saved resets are off for whoever is signed in now."
                    + " Reminders already set for an earlier sign-in still come.")
        } else if list?.problem?.isNoList == true {
            self.init(name: name, state: .unlisted)
        } else if let reason = list?.failingReason, let checkedAt = list?.checkedAt {
            let since = UsageFormatting.updatedStamp(
                checkedAt, now: now, calendar: calendar, timeZone: calendar.timeZone, locale: locale)
            self.init(
                name: name, state: .unread,
                problem: "saved resets haven't been checked since \(since). \(reason) Until that changes,"
                    + " you may not hear of a new one.")
        } else {
            self.init(name: name, state: isRead ? .on : .unread)
        }
    }
}

/// What the settings promise. A reminder needs saved resets the app asks for,
/// "Send alerts" and macOS's yes, so no sentence here may promise one that
/// isn't coming.
public enum AlertsPhrasing {
    public struct Line: Sendable, Equatable {
        public let text: String
        public let state: ResetWatch.State
    }

    /// One line for the accounts it is true of, named only when there are
    /// several lines. Without any, its agent is hidden or nothing of it is
    /// metered, and then announced resets aren't told either.
    public static func lines(
        for watches: [ResetWatch], announcer: String, app: String, isSending: Bool
    ) -> [Line] {
        guard !watches.isEmpty else {
            return [Line(text: "No \(announcer) account is shown right now, so nothing is told.", state: .off)]
        }
        let states = ResetWatch.State.allCases.flatMap { state in
            watches.filter { $0.state == state }.map(\.problem)
                .reduce(into: [String?]()) { if !$0.contains($1) { $0.append($1) } }
                .map { (state, $0) }
        }
        return states.map { state, problem in
            let what = switch state {
            case .on:
                (isSending ? "" : "with alerts on and allowed by macOS, ")
                    + "you hear of each new reset, and again 3 days, 1 day and 3 hours before it ends."
                    + " A reminder due at night comes the evening before."
                    + " Once \(app) has told you of a reset, its reminders come even while the app is closed."
            // Not "no reminder": what macOS holds already still comes.
            case .unread: problem ?? "saved resets can't be checked, so you may not hear of a new one."
            case .unlisted:
                "\(announcer) gives no list for \(watches.filter { $0.state == .unlisted }.count == 1 ? "this account" : "these accounts"),"
                    + " so you hear of a new reset only when it's announced."
            case .unshown:
                "only resets \(announcer) announces, until you have seen the notice about saved resets in the panel."
                    + " No reminder comes before a saved reset ends."
            case .off: problem ?? "only resets \(announcer) announces. No reminder comes before a saved reset ends."
            }
            return Line(
                text: sentence(what, about: states.count > 1
                    ? watches.filter { $0.state == state && $0.problem == problem } : []),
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
