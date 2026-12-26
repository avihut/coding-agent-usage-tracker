import Foundation

/// Whether a sign-in may be asked about its saved resets. On from the start
/// (spec §10), and yet NOBODY IS ASKED ABOUT BEFORE A PERSON WAS SHOWN THE
/// NOTICE for that sign-in: it takes a date from which it may be asked, and
/// only a face that really showed the notice, a click on the switch or
/// `resets on` writes one.
///
/// Two values per sign-in, in the settings the app, the daemon and the command
/// share. Two keys and not one list: with three writers, the last one to save
/// a list would wipe out somebody else's "off". Both lie in the same file, so
/// if it is lost or can't be read, the date is gone too and nothing is asked.
///
/// Unchecked, because Foundation doesn't say in the type what it documents:
/// `UserDefaults` may be used from any thread. There is no other state.
public struct SavedResetsSwitch: @unchecked Sendable {
    public enum Standing: Equatable, Sendable {
        /// Asked from then on; nil = turned on by hand before these keys.
        case on(from: Date?)
        /// A person's word. It wins over everything.
        case turnedOff
        /// Nobody can have read what it does and what it risks.
        case notShown

        public var isOn: Bool { if case .on = self { true } else { false } }
        var from: Date? { if case .on(let from) = self { from } else { nil } }
    }

    /// From the first showing to the first request, at the least: time to read
    /// it and to turn it off. The next ordinary refresh can be a second away.
    public static let wait: TimeInterval = 600

    private static let offKey = "savedResetsOff."
    private static let fromKey = "savedResetsFrom."

    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults) { self.defaults = defaults }

    /// `owner` is `SavedResetsLedger.owner(of:)`: per sign-in, not per folder.
    /// A value that can't be understood counts as off, or as not shown.
    public func standing(of owner: String) -> Standing {
        if defaults.object(forKey: Self.offKey + owner) != nil { return .turnedOff }
        if turnedOnByHand.contains(owner) { return .on(from: nil) }
        return (defaults.object(forKey: Self.fromKey + owner) as? Date).map { .on(from: $0) } ?? .notShown
    }

    func mayAsk(_ owner: String, at now: Date) -> Bool {
        guard case .on(let from) = standing(of: owner) else { return false }
        return from.map { now >= $0 } ?? true
    }

    // MARK: - A person's own click or command

    /// They read the risk beside it, so there is no wait. The date first: a
    /// crash in between leaves it off. False when it couldn't be saved.
    @discardableResult
    public func turnOn(_ owner: String, now: Date = Date()) -> Bool {
        defaults.set(now, forKey: Self.fromKey + owner)
        defaults.removeObject(forKey: Self.offKey + owner)
        forgetByHand(owner)
        return isSaved && standing(of: owner).isOn
    }

    /// "Off" first: a crash in between leaves it off. False when it couldn't
    /// be saved.
    @discardableResult
    public func turnOff(_ owner: String, now: Date = Date()) -> Bool {
        defaults.set(now, forKey: Self.offKey + owner)
        forget(owner)
        return isSaved && standing(of: owner) == .turnedOff
    }

    /// Out of this process, so that whoever is told next reads the new value.
    private var isSaved: Bool { defaults.synchronize() }

    /// The account's data is deleted. "Off" stays: whoever signs in again
    /// hasn't changed their mind.
    public func forget(_ owner: String) {
        defaults.removeObject(forKey: Self.fromKey + owner)
        forgetByHand(owner)
    }

    // MARK: - The host's

    /// A person was shown the notice, so the wait begins. The first showing
    /// counts. False when nothing may be asked after all.
    func noteShown(_ owner: String, at now: Date) -> Bool {
        if standing(of: owner) == .notShown {
            defaults.set(now + Self.wait, forKey: Self.fromKey + owner)
        }
        return standing(of: owner).isOn
    }

    /// Shown while the clock was ahead: the wait never lasts longer than it
    /// does from now. The end of a wait that is still on.
    @discardableResult
    func followClock(_ owner: String, at now: Date) -> Date? {
        guard let from = standing(of: owner).from, from > now else { return nil }
        let latest = now + Self.wait
        guard from > latest else { return from }
        defaults.set(latest, forKey: Self.fromKey + owner)
        return latest
    }

    // MARK: - Turned on before these keys

    /// Read, never written: `Profile.savedResetsIdentityKey` of a build in
    /// which it was off until a person turned it on beside the risk.
    private var turnedOnByHand: Set<String> {
        Set(ProfileStore.load(from: defaults).compactMap { $0.savedResetsIdentityKey.map(SavedResetsLedger.owner) })
    }

    /// An older daemon knows only this one, and reads it before every request.
    private func forgetByHand(_ owner: String) {
        guard turnedOnByHand.contains(owner) else { return }
        ProfileStore.save(
            ProfileStore.load(from: defaults).map {
                var profile = $0
                if profile.savedResetsIdentityKey.map(SavedResetsLedger.owner) == owner {
                    profile.savedResetsIdentityKey = nil
                }
                return profile
            }, to: defaults)
    }
}
