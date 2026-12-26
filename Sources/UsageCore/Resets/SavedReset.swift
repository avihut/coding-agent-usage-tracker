import Foundation

/// Limit resets of one kind and one end that an account holds (spec §10
/// amendment 2026-12-25, saved resets). There is no id here on purpose: a
/// reset's own never leaves the function that read it.
public struct SavedReset: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case weekly, model, session
        /// One this build doesn't know. Its count and end are still told; what
        /// it refills isn't.
        case unknown
    }

    public enum Availability: String, Codable, Sendable {
        case now
        /// The person's, and counted; it waits for the limit to be full.
        case whenLimitFull
        /// Held back by the vendor: listed, never counted as available.
        case notNow
        /// It hasn't started: listed and not counted either. Read off the
        /// clock (`availability(at:)`), never stored.
        case notYet
    }

    public let kind: Kind
    /// Which model a `model` reset refills, as the account's limits name it.
    public let model: String?
    public let count: Int
    /// Set only when it lay ahead at the time of the answer.
    public let startsAt: Date?
    /// Nil = the vendor names no end.
    public let endsAt: Date?
    /// As the vendor told it; a face asks `availability(at:)`.
    public let availability: Availability

    public init(
        kind: Kind, model: String? = nil, count: Int, startsAt: Date? = nil, endsAt: Date?,
        availability: Availability = .now
    ) {
        self.kind = kind
        self.model = model
        self.count = count
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.availability = availability
    }

    /// Checked whenever one is shown, so an old answer never offers one that
    /// is over.
    public func isOver(at now: Date) -> Bool { endsAt.map { $0 <= now } ?? false }

    public func availability(at now: Date) -> Availability {
        startsAt.map { $0 > now } ?? false ? .notYet : availability
    }

    /// A model's reset under that model's name. Without one there is nothing
    /// true to say about what it refills.
    func naming(model name: String?) -> SavedReset {
        guard kind == .model else { return self }
        return SavedReset(
            kind: name == nil ? .unknown : .model, model: name, count: count, startsAt: startsAt,
            endsAt: endsAt, availability: availability)
    }

    /// One entry per kind, end (to the minute) and availability; the soonest
    /// end first.
    static func merged(_ resets: [SavedReset]) -> [SavedReset] {
        let minute = { (date: Date?) in date.map { Int($0.timeIntervalSince1970 / 60) } }
        let all = resets.reduce(into: [SavedReset]()) { merged, next in
            guard let index = merged.firstIndex(where: {
                $0.kind == next.kind && $0.model == next.model && $0.availability == next.availability
                    && minute($0.endsAt) == minute(next.endsAt)
                    && minute($0.startsAt) == minute(next.startsAt)
            }) else { return merged.append(next) }
            let held = merged[index]
            merged[index] = SavedReset(
                kind: held.kind, model: held.model, count: held.count + next.count,
                startsAt: held.startsAt, endsAt: held.endsAt, availability: held.availability)
        }
        return all.enumerated().sorted {
            let (a, b) = ($0.element.endsAt ?? .distantFuture, $1.element.endsAt ?? .distantFuture)
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }
}

/// Why there is no clear answer. None of these ever means "no resets".
public enum SavedResetsFailure: String, Codable, Sendable {
    case refused
    /// The agent's version on this Mac isn't enough for the vendor.
    case tooOld
    /// No version of the agent seen lately, so nothing honest to name.
    case noVersion
    case offline
    case signInExpired
    case unreadable
    /// The vendor gives this account no list. An answer, though not "none":
    /// that would be a list with nothing in it.
    case notListed
    /// The time of a request couldn't be written down, so none is sent.
    case notSaved
    /// The agent's sessions are still being read, and they name the version.
    case stillReading

    /// Answered with a no: it isn't asked again for a day.
    var stopsAsking: Bool { self == .refused || self == .tooOld || self == .notListed }
}

public enum SavedResetsOutcome: Sendable, Equatable {
    /// The vendor's list; an empty one means none are left.
    case known([SavedReset])
    case failed(SavedResetsFailure, retryAfter: TimeInterval? = nil)
    /// The token was refused, for this request or altogether: the next
    /// ordinary request tells which (`SavedResetsLedger.noteOrdinary`).
    case signInRefused
}

/// How a provider finds out which resets an account holds. A provider without
/// one has no such switch, and nothing is asked for a sign-in before a person
/// was shown the notice about it, nor once it is off (`SavedResetsSwitch`).
public protocol SavedResetsSource: Sendable {
    /// The agent's version to name, from its own sessions on this Mac; nil =
    /// none seen lately, and then nothing is asked.
    func agentVersion(in sessions: [SessionSummary], now: Date) -> String?
    /// One request, no retry. The token lives in this call only.
    func ask(accessToken: String, version: String) async -> SavedResetsOutcome
    var words: SavedResetsWords { get }
}

/// Everything about saved resets that names the vendor, for every face.
public struct SavedResetsWords: Sendable {
    /// What the switch does and what it risks: beside it, on or off.
    public let consent: String
    /// The notice that it is on, the risk first. Shown whole or not at all: it
    /// is what a person has to have read before anything is asked.
    public let onTitle: String
    public let onText: String
    /// The alert that leads to that notice, and never stands for it.
    public let alertTitle: String
    public let alertText: String
    /// What a person misses while it is off.
    public let withoutIt: String
    public let privacyLine: String
    /// "Look on Claude's usage page".
    public let lookYourself: String
    /// "weekly reset", without a count.
    public let name: @Sendable (SavedReset.Kind, String?) -> String
    /// Completes "It …"; nil when nothing is known.
    public let effect: @Sendable (SavedReset.Kind, String?) -> String?
    /// A sentence for the panel and one word or two for a terminal.
    public let reason: @Sendable (SavedResetsFailure) -> (sentence: String, short: String)

    public init(
        consent: String, onTitle: String, onText: String, alertTitle: String, alertText: String,
        withoutIt: String, privacyLine: String, lookYourself: String,
        name: @escaping @Sendable (SavedReset.Kind, String?) -> String,
        effect: @escaping @Sendable (SavedReset.Kind, String?) -> String?,
        reason: @escaping @Sendable (SavedResetsFailure) -> (sentence: String, short: String)
    ) {
        self.consent = consent
        self.onTitle = onTitle
        self.onText = onText
        self.alertTitle = alertTitle
        self.alertText = alertText
        self.withoutIt = withoutIt
        self.privacyLine = privacyLine
        self.lookYourself = lookYourself
        self.name = name
        self.effect = effect
        self.reason = reason
    }
}
