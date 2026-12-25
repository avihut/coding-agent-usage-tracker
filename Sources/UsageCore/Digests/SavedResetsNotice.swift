import CoreGraphics
import Foundation

/// The notice that saved resets are on, as a face shows it: the text once, and
/// then every sign-in it is about. The digest has one notice for each, because
/// a face has to say which ones it showed.
public struct SavedResetsNotice: Sendable, Equatable, Identifiable {
    public struct Account: Sendable, Equatable, Identifiable {
        /// The digest's notice id, for `noticesShown` and `dismissNotice`.
        public let id: String
        /// For `savedResetsOff`.
        public let owner: String
        /// `NoticeCard.account`: never an email, absent with one account.
        public let name: String?
        /// A `ProfileKey`, for a face that has a name of its own for it.
        public let profile: String?
    }

    public let title: String
    /// Whole or not at all.
    public let text: String
    public let accounts: [Account]
    /// The ones nobody was shown yet.
    public let unshown: [String]

    public var id: String { accounts.map(\.id).joined(separator: " ") }
}

extension NoticesCard {
    /// One for each text: that is, for each provider that has such a request.
    public var savedResetsNotices: [SavedResetsNotice] {
        let mine = items.filter { $0.isAboutSavedResetsOn && $0.owner != nil && $0.detail != nil }
        let texts = mine.reduce(into: [NoticeCard]()) { all, item in
            if !all.contains(where: { $0.title == item.title && $0.detail == item.detail }) { all.append(item) }
        }
        return texts.map { first in
            let same = mine.filter { $0.title == first.title && $0.detail == first.detail }
                .sorted { ($0.occurredAt, $0.id) < ($1.occurredAt, $1.id) }
            return SavedResetsNotice(
                title: first.title, text: first.detail ?? "",
                accounts: same.map {
                    .init(id: $0.id, owner: $0.owner ?? "", name: $0.account, profile: $0.profile)
                },
                unshown: same.filter { !$0.seen }.map(\.id))
        }
    }

    /// Everything else, for the list below it.
    public var otherItems: [NoticeCard] { items.filter { !$0.isAboutSavedResetsOn } }
}

/// Whether somebody can have read a notice that a window shows: all of it was
/// on the screen for a while without a break, and a hand was on this Mac. A
/// panel can stay open on an empty desk. In doubt it wasn't shown.
public struct NoticeShowing: Sendable {
    public static let atLeast: TimeInterval = 2
    /// How long after the last sign of a hand somebody is still there.
    public static let presence: TimeInterval = 60
    /// How often a face looks. A longer gap is a Mac that slept.
    public static let step: TimeInterval = 0.5

    private var wholeSince: Date?
    private var lookedAt: Date?
    private var handAt: Date?
    private var pointer: CGPoint?

    public init() {}

    /// A person's click opened the window.
    public mutating func noteHand(at now: Date) { handAt = now }

    /// `pointer` is where the mouse is now, wherever that is.
    public mutating func look(isWhole: Bool, pointer now: CGPoint, at date: Date) -> Bool {
        if let pointer, pointer != now { handAt = date }
        pointer = now
        let isUnbroken = lookedAt.map { (0...Self.atLeast).contains(date.timeIntervalSince($0)) } ?? false
        lookedAt = date
        guard isWhole else {
            wholeSince = nil
            return false
        }
        let since = isUnbroken ? wholeSince ?? date : date
        wholeSince = since
        guard let handAt, (0...Self.presence).contains(date.timeIntervalSince(handAt)) else { return false }
        return date.timeIntervalSince(since) >= Self.atLeast
    }

    /// Not a line of it is cut off. Both in the same coordinates.
    public static func isWhole(_ notice: CGRect, in visible: CGRect) -> Bool {
        notice.width > 1 && notice.height > 1 && visible.insetBy(dx: -0.5, dy: -0.5).contains(notice)
    }
}
