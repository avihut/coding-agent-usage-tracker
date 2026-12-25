import Foundation

/// An alert macOS is to show later, whether or not the app runs then.
public struct PlannedAlert: Sendable, Equatable {
    public let alert: Alert
    public let at: Date

    public init(alert: Alert, at: Date) {
        self.alert = alert
        self.at = at
    }
}

extension AlertMemory {
    /// What one account's list held, as far as alerts are concerned.
    struct List: Codable, Sendable, Equatable {
        let account: String
        /// Whose it was (`SavedResetsStatus.owner`).
        let owner: String
        var checkedAt: Date
        var resets: [Reset] = []
    }

    struct Reset: Codable, Sendable, Equatable, ResetNamed {
        /// As last answered, so that it can be reminded of while nobody
        /// answers. Its code and end are the first ones: both are in its ids.
        var held: HeldReset
        var seenAt: Date
        /// The count the person was told of.
        var told = 0
        var toldAt: Date?
        /// Told by an announcement already: its own alert needs no banner.
        var isQuiet = false
        /// The reminders macOS holds or held (`ResetReminders.steps`).
        var given: [Int] = []
        /// The last one that is known to have come.
        var shown: Int?

        var what: String { held.what }
        var isUnknown: Bool { held.isUnknown }
        var endsAt: Date? { held.endsAt }
        var id: String { held.id }

        func hasShown(_ step: Int) -> Bool { shown.map { $0 <= step } ?? false }
    }

    var lists: [List] {
        get { saved ?? [] }
        set { saved = newValue.isEmpty ? nil : newValue }
    }

    var hasSavedResets: Bool { lists.contains { !$0.resets.isEmpty } }

    func list(of account: AlertAccount) -> List? { lists.first { $0.account == account.key } }

    func reset(_ id: String, account: String) -> Reset? {
        lists.first { $0.account == account }?.resets.first { $0.id == id }
    }

    /// Does nothing for one that went meanwhile.
    mutating func edit(_ id: String, account: String, _ body: (inout Reset) -> Void) {
        guard let list = lists.firstIndex(where: { $0.account == account }),
              let index = lists[list].resets.firstIndex(where: { $0.id == id })
        else { return }
        body(&lists[list].resets[index])
    }

    /// Takes in every account's list. ONLY A CLEAR ANSWER takes a reset away or
    /// lowers its count, except for the person's own switch and another owner.
    /// An account that isn't shown changes nothing.
    mutating func followSaved(_ accounts: [AlertAccount], now: Date) {
        for account in accounts {
            // The app promises that the list is deleted with the switch.
            guard account.asksForSaved else {
                lists.removeAll { $0.account == account.key }
                continue
            }
            if let owner = account.saved?.owner {
                lists.removeAll { $0.account == account.key && $0.owner != owner }
            }
            guard let answer = HeldReset.list(in: account.saved, at: now) else { continue }
            follow(answer.held, checkedAt: answer.checkedAt, owner: answer.owner, account: account.key, now: now)
        }
        for list in lists.indices {
            // Never later than now, or a clock that was once ahead would hold
            // back whatever comes next.
            lists[list].checkedAt = min(lists[list].checkedAt, now)
            lists[list].resets.removeAll { $0.endsAt.map { $0 <= now } ?? false }
            for reset in lists[list].resets.indices {
                lists[list].resets[reset].seenAt = min(lists[list].resets[reset].seenAt, now)
                lists[list].resets[reset].toldAt = lists[list].resets[reset].toldAt.map { min($0, now) }
            }
        }
    }

    private mutating func follow(
        _ held: [HeldReset], checkedAt: Date, owner: String, account: String, now: Date
    ) {
        let known = lists.first { $0.account == account }
        // A digest left by a stopped engine knows less than this file.
        if let known, known.isNewer(than: checkedAt, at: now) { return }
        let pairs = ResetMatch.pair(held, with: known?.resets ?? [])
        var list = List(account: account, owner: owner, checkedAt: checkedAt)
        list.resets = zip(held, pairs).map { held, index in
            guard var reset = index.flatMap({ known?.resets[$0] }) else { return Reset(held: held, seenAt: now) }
            reset.told = held.stillTold(reset.told, before: reset.held.total)
            reset.held = held.known(as: reset.held)
            return reset
        }
        settleAnnouncements(&list, held: held)
        lists.removeAll { $0.account == account }
        lists.append(list)
    }

    /// The first answer after an announcement was told: if exactly one reset
    /// is new in it, that is the announced one, and it was told. Among several
    /// it can't be found, and swallowing the wrong one would be worse than
    /// telling one twice.
    private mutating func settleAnnouncements(_ list: inout List, held: [HeldReset]) {
        let open = announcements.indices.filter {
            announcements[$0].account == list.account && announcements[$0].isAnswered != true
                && announcements[$0].toldAt < list.checkedAt
        }
        guard !open.isEmpty else { return }
        for index in open { announcements[index].isAnswered = true }
        let new = zip(held, list.resets).map { max(0, $0.usable - $1.told) }
        guard new.reduce(0, +) == 1, let index = new.firstIndex(of: 1) else { return }
        list.resets[index].isQuiet = true
    }
}

extension AlertMemory.List {
    /// Without the ones that ended since the last look.
    func current(at now: Date) -> [AlertMemory.Reset] {
        resets.filter { $0.endsAt.map { $0 > now } ?? true }
    }

    /// The digest carries whole seconds, so a second is no difference.
    func isNewer(than checkedAt: Date, at now: Date) -> Bool {
        min(self.checkedAt, now).timeIntervalSince(checkedAt) > 1
    }
}

/// The rule for an account's own list: every reset once when it can be used,
/// and again before it ends. Pure over the accounts, the memory and the clock.
enum SavedResetAlerts {
    /// One reset of one account.
    struct Name: Sendable, Equatable {
        let account: String
        let reset: String

        func id(_ suffix: String) -> String { "\(Self.start(account))\(reset)|\(suffix)" }
        func id(_ step: Int) -> String { id("\(step)h") }
        /// What every id of the account's resets starts with.
        static func start(_ account: String) -> String { "\(Alert.prefix)\(account)|saved|" }
    }

    struct News: Sendable, Equatable {
        let alert: Alert
        let name: Name
        let count: Int
    }

    struct Reminder: Sendable, Equatable {
        let planned: PlannedAlert
        let name: Name
        let step: Int
    }

    struct Plan: Sendable, Equatable {
        /// The newest one due of each reset, unless it is known to have come.
        var due: [Reminder] = []
        var later: [Reminder] = []
        var standing = Standing()
    }

    /// What may stay in Notification Center.
    struct Standing: Sendable, Equatable {
        var ids: Set<String> = []
        /// Accounts nothing is known of, as after `alerts.json` was lost:
        /// whatever there is of them stays.
        var untouched: [String] = []

        func allows(_ id: String) -> Bool {
            ids.contains(id) || untouched.contains { id.hasPrefix(Name.start($0)) }
        }
    }

    static func isOurs(_ id: String) -> Bool {
        let parts = id.split(separator: "|", omittingEmptySubsequences: false)
        return parts.count > 2 && parts[0] + "|" == Alert.prefix && parts[2] == "saved"
    }

    /// Only from a list that speaks for whoever is signed in now.
    static func news(
        for accounts: [AlertAccount], told memory: AlertMemory, now: Date, calendar: Calendar, locale: Locale
    ) -> [News] {
        accounts.flatMap { account -> [News] in
            guard let list = memory.list(of: account),
                  HeldReset.list(in: account.saved, at: now)?.owner == list.owner
            else { return [] }
            return list.current(at: now).compactMap { reset in
                guard reset.held.usable > reset.told else { return nil }
                let name = Name(account: account.key, reset: reset.id)
                return News(
                    alert: Alert(
                        id: name.id("new"), title: ResetWords.available(reset.held), subtitle: account.title,
                        body: ResetWords.availableText(reset.held, readAt: now, checkedAt: list.checkedAt) {
                            ResetWords.moment($0, calendar: calendar, locale: locale)
                        },
                        providerID: account.providerID, isQuiet: reset.isQuiet),
                    name: name, count: reset.held.usable)
            }
        }
    }

    /// From what was last known, whatever the digest says now: not knowing
    /// ends no reset, and `followSaved` takes in every clear answer first.
    static func plan(
        for accounts: [AlertAccount], told memory: AlertMemory, now: Date, calendar: Calendar, locale: Locale
    ) -> Plan {
        var plan = Plan()
        for account in accounts where account.asksForSaved {
            guard let list = memory.list(of: account) else {
                plan.standing.untouched.append(account.key)
                continue
            }
            for reset in list.current(at: now) {
                let name = Name(account: account.key, reset: reset.id)
                let reminders = reminders(
                    of: reset, checkedAt: list.checkedAt, name: name, account: account, now: now,
                    calendar: calendar, locale: locale)
                plan.later += reminders.filter { $0.planned.at > now }
                // One alert left standing for each reset: the newest.
                let due = reminders.last { $0.planned.at <= now }
                if let due {
                    plan.standing.ids.insert(due.planned.alert.id)
                    if !reset.hasShown(due.step) { plan.due.append(due) }
                }
                if reset.held.usable > 0, due.map({ !reset.hasShown($0.step) }) ?? true {
                    plan.standing.ids.insert(name.id("new"))
                }
            }
        }
        return plan
    }

    private static func reminders(
        of reset: AlertMemory.Reset, checkedAt: Date, name: Name, account: AlertAccount,
        now: Date, calendar: Calendar, locale: Locale
    ) -> [Reminder] {
        guard let endsAt = reset.endsAt else { return [] }
        return ResetReminders.times(
            seenAt: reset.toldAt ?? reset.seenAt, wasTold: reset.toldAt != nil, endsAt: endsAt,
            calendar: calendar
        ).map { time in
            let body = ResetWords.endingText(
                reset.held, endsAt: endsAt, readAt: max(time.at, now), checkedAt: checkedAt) {
                    ResetWords.moment($0, calendar: calendar, locale: locale)
                }
            let alert = Alert(
                id: name.id(time.step), title: ResetWords.ending(reset.held), subtitle: account.title, body: body,
                providerID: account.providerID)
            return Reminder(planned: PlannedAlert(alert: alert, at: time.at), name: name, step: time.step)
        }
    }
}
