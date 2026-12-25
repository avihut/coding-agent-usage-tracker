import Foundation

/// The notice that saved resets are on, for one sign-in nobody was shown it for
/// (spec §10). The alert only leads there: it isn't the notice, and nothing is
/// asked because of it.
public struct UnshownNotice: Sendable, Equatable {
    /// `NoticeCard.owner`.
    public let owner: String
    /// `NoticeCard.account`: there wherever the agent has several.
    let name: String?
    let title: String
    let text: String

    public init(owner: String, name: String?, words: SavedResetsWords) {
        self.owner = owner
        self.name = name
        title = words.alertTitle
        text = words.alertText
    }
}

extension NoticesCard {
    /// The notice that whoever is signed in to this account still has to be
    /// shown.
    public func unshown(of account: String, words: SavedResetsWords) -> UnshownNotice? {
        items.first { $0.isAboutSavedResetsOn && !$0.seen && $0.profile == account }.flatMap { card in
            card.owner.map { UnshownNotice(owner: $0, name: card.account, words: words) }
        }
    }
}

/// The rule: once per sign-in, one alert for all of an agent's accounts that
/// need it at the same time, never at night, and gone with the last notice.
enum UnshownNoticeAlerts {
    struct News: Sendable, Equatable {
        let alert: Alert
        let owners: [String]
    }

    static func news(
        for accounts: [AlertAccount], told: [String], now: Date, calendar: Calendar, locale: Locale
    ) -> [News] {
        let hour = calendar.component(.hour, from: now)
        guard (ResetReminders.nightEnds..<ResetReminders.nightStarts).contains(hour) else { return [] }
        let new = accounts.filter { $0.unshown.map { !told.contains($0.owner) } ?? false }
        let providers = new.reduce(into: [String]()) { if !$0.contains($1.providerID) { $0.append($1.providerID) } }
        return providers.compactMap { provider in
            let mine = new.filter { $0.providerID == provider }
            guard let first = mine.first, let notice = first.unshown else { return nil }
            let owners = Set(mine.compactMap(\.unshown?.owner)).sorted()
            let names = mine.compactMap(\.unshown?.name)
            return News(
                alert: Alert(
                    id: id(owners, account: first.key), title: notice.title,
                    subtitle: names.isEmpty
                        ? first.agentName
                        : "\(first.agentName) · \(names.formatted(.list(type: .and).locale(locale)))",
                    body: notice.text, providerID: provider, account: first.key),
                owners: owners)
        }
    }

    /// Whose alerts may stay in Notification Center; nil while that can't be
    /// told for every account.
    static func standing(for accounts: [AlertAccount]) -> Set<String>? {
        guard accounts.allSatisfy({ $0.announced != nil }) else { return nil }
        return Set(accounts.compactMap(\.unshown?.owner))
    }

    private static let part = "|unshown|"

    static func id(_ owners: [String], account: String) -> String {
        "\(Alert.prefix)\(account)\(part)\(owners.joined(separator: "+"))"
    }

    /// Nil for the alert of anything else.
    static func owners(in id: String) -> [String]? {
        guard let range = id.range(of: part) else { return nil }
        return id[range.upperBound...].split(separator: "+").map(String.init)
    }
}
