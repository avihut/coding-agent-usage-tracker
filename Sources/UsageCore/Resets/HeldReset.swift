import CryptoKit
import Foundation

/// What tells one saved reset from another, for whoever compares two lists.
protocol ResetNamed {
    /// Its kind and name.
    var what: String { get }
    /// A kind that couldn't be named, so any other name may be the same one's.
    var isUnknown: Bool { get }
    var endsAt: Date? { get }
}

extension ResetNamed {
    func isSame(as other: some ResetNamed) -> Bool {
        what == other.what && !ResetStamp.moved(endsAt, other.endsAt)
    }
}

/// Finds the resets of one list again in the next. They have no id, so what
/// counts is the kind, the name and the end (`ResetStamp`), never how many
/// there are or whether they can be used.
enum ResetMatch {
    /// The same ones together, in the order of the first of each.
    static func gathered<Item: ResetNamed>(_ items: [Item]) -> [[Item]] {
        items.reduce(into: []) { all, item in
            if let index = all.firstIndex(where: { $0[0].isSame(as: item) }) {
                all[index].append(item)
            } else {
                all.append([item])
            }
        }
    }

    /// For each new one, which old one it is. A model's reset is "unknown"
    /// whenever the limits don't show exactly one model, so an unknown one is
    /// also the same as whatever ends with it and has no better match: it must
    /// not be news each time that changes.
    static func pair<New: ResetNamed, Old: ResetNamed>(_ new: [New], with old: [Old]) -> [Int?] {
        var free = Set(old.indices)
        var found: [Int?] = new.map { item in
            let index = old.indices.first { free.contains($0) && item.isSame(as: old[$0]) }
            if let index { free.remove(index) }
            return index
        }
        for (position, item) in new.enumerated() where found[position] == nil {
            guard let index = free.sorted().first(where: {
                (item.isUnknown || old[$0].isUnknown) && !ResetStamp.moved(item.endsAt, old[$0].endsAt)
            }) else { continue }
            free.remove(index)
            found[position] = index
        }
        return found
    }
}

extension SavedReset: ResetNamed {
    var what: String { "\(kind.rawValue)\n\(model ?? "")" }
    var isUnknown: Bool { kind == .unknown }

    /// Whether `new` holds a reset that `old` didn't.
    static func isMore(in new: [SavedReset], than old: [SavedReset]) -> Bool {
        let new = ResetMatch.gathered(new), old = ResetMatch.gathered(old)
        let pairs = ResetMatch.pair(new.map { $0[0] }, with: old.map { $0[0] })
        return zip(new, pairs).contains { items, index in
            items.reduce(0) { $0 + $1.count } > (index.map { old[$0].reduce(0) { $0 + $1.count } } ?? 0)
        }
    }
}

extension SavedResetGroup: ResetNamed {
    var what: String { "\(kind)\n\(name)" }
    var isUnknown: Bool { kind == SavedReset.Kind.unknown.rawValue }

    func isUsable(at now: Date) -> Bool {
        switch SavedReset.Availability(rawValue: availability) {
        case .now, .whenLimitFull: true
        case .notYet: startsAt.map { $0 <= now } ?? false
        case .notNow, nil: false
        }
    }
}

/// An account's saved resets of one kind and one end, usable or not: what the
/// alerts and the panel's notices tell as one thing.
struct HeldReset: Codable, Sendable, Equatable, ResetNamed {
    /// Its owner, kind and name as a short code. Kept from the first time it
    /// was seen.
    var code: String
    var isUnknown: Bool
    var endsAt: Date?
    /// "weekly reset", without a count.
    let name: String
    /// Completes "It …"; nil when nothing is known.
    let effect: String?
    /// How many can be used, now or once the limit is full.
    let usable: Int
    /// With the ones held back or not started.
    let total: Int
    /// `SavedReset.Availability` of the ones to speak of: the usable ones if
    /// there are any.
    let availability: String
    let startsAt: Date?

    var what: String { code }
    var count: Int { usable > 0 ? usable : total }

    /// Its name in ids: the end as first seen, so a stamp that wobbles by a
    /// second doesn't change it.
    var id: String { Self.id(code: code, endsAt: endsAt) }

    static func id(code: String, endsAt: Date?) -> String {
        "\(code)|\(endsAt.map { String(Int($0.timeIntervalSince1970) / 60) } ?? "-")"
    }

    typealias Answer = (owner: String, checkedAt: Date, held: [HeldReset])

    /// The last clear answer in `status`, whoever may ask for a newer one now;
    /// nil when there is none to go by. `cantCheck` carries it too, and it says
    /// as much as on the day it came.
    static func list(in status: SavedResetsStatus?, at now: Date) -> Answer? {
        guard let status, let owner = status.owner, let checkedAt = status.checkedAt,
              status.stateValue == .known || status.stateValue == .cantCheck
        else { return nil }
        let held = ResetMatch.gathered(status.groups(at: now).filter { $0.count >= 1 })
            .map { HeldReset($0, owner: owner, at: now) }
        return (owner, checkedAt, held)
    }

    private init(_ groups: [SavedResetGroup], owner: String, at now: Date) {
        let usable = groups.filter { $0.isUsable(at: now) }
        let spoken = usable.first { $0.availability == SavedReset.Availability.now.rawValue }
            ?? usable.first ?? groups[0]
        code = SHA256.hash(data: Data("\(owner)\n\(groups[0].what)".utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        isUnknown = groups[0].isUnknown
        endsAt = groups[0].endsAt
        name = spoken.name
        effect = spoken.effect
        self.usable = usable.reduce(0) { $0 + $1.count }
        total = groups.reduce(0) { $0 + $1.count }
        availability = spoken.availability
        startsAt = spoken.startsAt
    }

    /// How many of the ones the person was told of are left, where the answer
    /// before had `total`. The ones that went were told: only what can be used
    /// is, and gets used. So the next one that can be used is news.
    func stillTold(_ told: Int, before total: Int) -> Int {
        max(0, told - max(0, total - self.total))
    }

    /// Today's facts under the name it was first given.
    func known(as first: some ResetNamed) -> HeldReset {
        var held = self
        held.code = first.what
        held.isUnknown = first.isUnknown
        held.endsAt = first.endsAt
        return held
    }
}
