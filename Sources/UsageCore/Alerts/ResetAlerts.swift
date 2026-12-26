import Foundation

/// One macOS alert, ready to send.
public struct Alert: Sendable, Equatable {
    /// What every id of ours starts with.
    public static let prefix = "reset|"

    /// macOS replaces an alert that has the same id.
    public let id: String
    public let title: String
    /// Agent and account: "Claude Code · Client work".
    public let subtitle: String
    public let body: String
    /// Whose usage page a click opens.
    public let providerID: String
    /// The account (`ProfileKey`) at which a click opens the panel instead.
    public let account: String?
    /// Back in Notification Center, without a banner: it was told before.
    public let isQuiet: Bool

    public init(
        id: String, title: String, subtitle: String, body: String, providerID: String,
        account: String? = nil, isQuiet: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.providerID = providerID
        self.account = account
        self.isQuiet = isQuiet
    }
}

/// A reset announced to one account, while the panel lists it.
public struct Announcement: Sendable, Equatable {
    /// Names the sentence and whose sign-in it reached.
    public let key: String
    /// When the offer behind it began.
    public let startsAt: Date
    public let words: VendorWords
    /// The notice's own last line (`NoticeCard.note`).
    public let note: String?
    /// Listed, and not to be told now: the account's own list shows no reset,
    /// or its answer is still to come. Not the same as gone.
    public let isQuiet: Bool
    /// Quiet only because the answer is still to come.
    public let isAsking: Bool

    public init(
        key: String, startsAt: Date, words: VendorWords, note: String? = nil, isQuiet: Bool = false,
        isAsking: Bool = false
    ) {
        self.key = key
        self.startsAt = startsAt
        self.words = words
        self.note = note
        self.isQuiet = isQuiet
        self.isAsking = isAsking
    }
}

extension NoticesCard {
    /// The announced resets among one account's pending notices, and the only
    /// place that knows how the digest marks them. One that was dismissed or
    /// withdrawn is no longer in the card.
    public func announcements(to account: String) -> [Announcement] {
        items.compactMap { item in
            guard item.profile == account, let key = item.resetKey, let words = item.words
            else { return nil }
            return Announcement(
                key: key, startsAt: item.occurredAt, words: words, note: item.note,
                isQuiet: item.quiet == true,
                isAsking: item.quiet == true && item.note == NoticePhrasing.unseenReset)
        }
    }
}

/// One account as the alerts see it.
public struct AlertAccount: Sendable, Equatable {
    /// The account's `ProfileKey`.
    public let key: String
    public let providerID: String
    public let agentName: String
    public let serviceName: String
    /// `ProfileFacts.privateName`, and only where the agent has several
    /// accounts: others may see the screen.
    public let name: String?
    /// Nil when the digest says nothing about notices, which is not "none".
    public let announced: [Announcement]?
    /// The account's own list; nil when the digest has none.
    public let saved: SavedResetsStatus?
    /// Whether the switch is on for whoever that list belongs to, or for who is
    /// signed in now. Off is a person's word that the list goes, which the
    /// digest's `off` isn't: that also stands for somebody else's sign-in.
    public let asksForSaved: Bool
    /// The notice that they are on, while nobody was shown it.
    public let unshown: UnshownNotice?

    public init(
        key: String, providerID: String, agentName: String, serviceName: String, name: String?,
        announced: [Announcement]?, saved: SavedResetsStatus? = nil, asksForSaved: Bool = false,
        unshown: UnshownNotice? = nil
    ) {
        self.key = key
        self.providerID = providerID
        self.agentName = agentName
        self.serviceName = serviceName
        self.name = name
        self.announced = announced
        self.saved = saved
        self.asksForSaved = asksForSaved
        self.unshown = unshown
    }

    var title: String { [agentName, name].compactMap(\.self).joined(separator: " · ") }
}

/// What was told already, in `alerts.json`: which announcement to which
/// account, never the sentence, and which saved resets
/// (`SavedResetAlerts.swift`).
struct AlertMemory: Codable, Sendable, Equatable {
    struct Told: Codable, Sendable, Equatable {
        let account: String
        /// `Announcement.key`.
        let key: String
        /// The look that found it. An offer that began later is another one,
        /// also in the same words.
        var toldAt: Date
        /// The first look that found the announcement gone.
        var missingSince: Date?
        /// Its alert was taken out of Notification Center while the person
        /// still had it there.
        var isTakenBack = false
        /// The account's own list has answered since (`settleAnnouncements`).
        var isAnswered: Bool?
    }

    /// Gone this long, an announcement is over: the same words after that are
    /// another offer. Anything shorter is a gap in what could be read.
    static let forgetsAfter: TimeInterval = 24 * 3600

    var announcements: [Told] = []
    /// Optional, or a file from before it couldn't be read and everything in
    /// it would be told again.
    var saved: [List]?
    /// The sign-ins whose notice about saved resets had its alert
    /// (`UnshownNoticeAlerts`). Once is enough, so they stay. Optional like
    /// `saved`.
    var toldUnshown: [String]?

    func told(_ key: String, account: String) -> Told? {
        announcements.first { $0.account == account && $0.key == key }
    }

    /// Never told, or its alert was taken back and it is listed again.
    func wants(_ key: String, account: String) -> Bool {
        told(key, account: account)?.isTakenBack != false
    }

    mutating func tell(_ key: String, account: String, at date: Date) {
        announcements.removeAll { $0.account == account && $0.key == key }
        announcements.append(Told(account: account, key: key, toldAt: date))
    }

    /// Before its switch goes off, what the account's own list had quieted:
    /// the list told it, or there was nothing to tell. Without the list its
    /// notice is loud again, and one that was used must not get a banner. One
    /// the list hadn't answered for yet is told like any other.
    mutating func settleQuiet(_ before: [AlertAccount], _ after: [AlertAccount], now: Date) {
        for account in after where !account.asksForSaved && lists.contains(where: { $0.account == account.key }) {
            for reset in before.first(where: { $0.key == account.key })?.announced ?? []
            where reset.isQuiet && !reset.isAsking && told(reset.key, account: account.key) == nil {
                announcements.append(
                    Told(account: account.key, key: reset.key, toldAt: now, isTakenBack: true))
            }
        }
    }

    mutating func takeBack(_ ids: Set<String>) {
        for index in announcements.indices
        where ids.contains(ResetAlerts.id(announcements[index].key, account: announcements[index].account)) {
            announcements[index].isTakenBack = true
        }
    }

    /// Takes in what is listed now, the quiet ones too: one that was used is
    /// not over, and forgetting it would tell it a second time. The day counts
    /// from the first look without the announcement, so a closed app counts too.
    /// An account that isn't shown, or that the digest says nothing about,
    /// changes nothing.
    mutating func follow(_ accounts: [AlertAccount], now: Date) {
        announcements = announcements.compactMap { told in
            guard let listed = accounts.first(where: { $0.key == told.account })?.announced else { return told }
            let found = listed.filter { $0.key == told.key }
            // Begun by now, too: one listed ahead of its start, as after a clock
            // was set back, would be forgotten and told at every look.
            if found.contains(where: { $0.startsAt > told.toldAt && $0.startsAt <= now }) { return nil }
            if let since = told.missingSince, now.timeIntervalSince(since) >= Self.forgetsAfter { return nil }
            var told = told
            // Never later than now: a clock that was once ahead would hold the
            // next offer back.
            told.toldAt = min(told.toldAt, now)
            told.missingSince = found.isEmpty ? min(told.missingSince ?? now, now) : nil
            return told
        }
    }

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// The rule behind the alert: every announced reset once per account, and
/// its alert stays no longer than its notice in the panel.
enum ResetAlerts {
    struct News: Sendable, Equatable {
        let alert: Alert
        let key: String
        let account: String
    }

    static func news(for accounts: [AlertAccount], told: AlertMemory) -> [News] {
        accounts.flatMap { account in
            (account.announced ?? []).compactMap { reset in
                guard !reset.isQuiet, told.wants(reset.key, account: account.key) else { return nil }
                let isQuiet = told.told(reset.key, account: account.key) != nil
                return News(
                    alert: alert(reset, account, isQuiet: isQuiet), key: reset.key, account: account.key)
            }
        }
    }

    /// The alerts that may stay in Notification Center; nil while that can't
    /// be told for every account.
    static func standing(for accounts: [AlertAccount]) -> Set<String>? {
        guard accounts.allSatisfy({ $0.announced != nil }) else { return nil }
        return Set(accounts.flatMap { account in
            (account.announced ?? []).filter { !$0.isQuiet }.map { id($0.key, account: account.key) }
        })
    }

    static func id(_ key: String, account: String) -> String {
        "\(Alert.prefix)\(account)|announced|\(key)"
    }

    private static func alert(_ reset: Announcement, _ account: AlertAccount, isQuiet: Bool) -> Alert {
        Alert(
            id: id(reset.key, account: account.key),
            title: NoticePhrasing.announcedReset(serviceName: account.serviceName),
            subtitle: account.title,
            // The vendor's words first, in quotes because they are theirs:
            // where a banner is too short, our own line is the one cut.
            body: ["“\(reset.words.whole)”", reset.note].compactMap(\.self).joined(separator: "\n"),
            providerID: account.providerID, isQuiet: isQuiet)
    }
}

extension VendorWords {
    /// Headline and text as one quote. A headline that was cut short has its
    /// whole line again in the text.
    var whole: String {
        guard let text else { return headline }
        if headline.hasSuffix("…"), text.hasPrefix(headline.dropLast()) { return text }
        return "\(headline)\n\(text)"
    }
}
