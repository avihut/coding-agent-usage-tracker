import Foundation

/// The digest's saved limit resets of one account (2026-12-25, additive):
/// absent where the provider can't list them, and from writers that predate
/// it. Facts for scripts and alerts, words for faces.
///
/// "None" and "don't know" are never mixed: only `known` with no groups means
/// that none are left.
public struct SavedResetsStatus: Codable, Sendable, Equatable {
    public enum State: String, Sendable {
        /// Not asked for: `offBecause` says why.
        case off
        /// On, and no answer to go by: nothing asked yet, or the last "none"
        /// is too old to repeat.
        case waiting
        /// `groups` is the vendor's list as it was at `checkedAt`.
        case known
        /// No clear answer: see `problem`. `groups` is the last list known,
        /// and its resets are still the person's.
        case cantCheck
    }

    /// Why nothing is asked. A state of its own would mean nothing to an older
    /// face or a script; "off" makes both do the right thing.
    public enum OffReason: String, Sendable {
        /// By a person, for this sign-in.
        case turnedOff
        /// Nobody was shown the notice yet.
        case notShown
        case noSignIn
    }

    public let state: String
    /// `OffReason`; only in `off`, and absent from an older writer.
    public let offBecause: String?
    /// "not asked yet: read the notice first"; only while that is why.
    public let offCaption: String?
    /// One per kind, end and availability, the soonest end first. Without the
    /// ones already over, which a reader checks again.
    public let groups: [SavedResetGroup]
    /// The last clear answer. An alert that saw this stamp has seen the list.
    public let checkedAt: Date?
    /// "as of 14:10", once the list is two hours old.
    public let asOfCaption: String?
    /// Present exactly in `cantCheck`.
    public let problem: SavedResetsProblem?
    /// Only in `known`, while the app has tried in vain for two hours or more:
    /// the list stands, and a new reset wouldn't be noticed. `checkedAt` is
    /// when it last was.
    public let failingSince: Date?
    /// "The sign-in ran out. Open Claude Code to renew it."; present exactly
    /// when `failingSince` is.
    public let failingReason: String?
    /// Whose resets these are: another value after somebody else signed in.
    /// Opaque, never shown; absent in `off`.
    public let owner: String?
    /// Only in `waiting`: when the app asks next. While it is asking, the
    /// soonest it could try again, which is how long "checking…" is to be
    /// believed: an engine that died can't take it back.
    public let nextCheckAt: Date?
    /// Only in `waiting`: "checking…" while the app is asking, else
    /// "next check 20:55". A face reads `waitLine(at:)`.
    public let waitCaption: String?

    static let checking = "checking…"
    public static let notShown = "not asked yet: read the notice first"
    /// What a face says when it can't tell more: a writer from before
    /// `waitCaption`, or a digest nobody has rewritten for a while.
    public static let notChecked = "not checked yet"

    public init(
        state: State, groups: [SavedResetGroup] = [], checkedAt: Date? = nil,
        asOfCaption: String? = nil, problem: SavedResetsProblem? = nil, owner: String? = nil,
        nextCheckAt: Date? = nil, waitCaption: String? = nil, offBecause: OffReason? = nil,
        failing: (since: Date, reason: String)? = nil
    ) {
        self.state = state.rawValue
        self.offBecause = offBecause?.rawValue
        offCaption = offBecause == .notShown ? Self.notShown : nil
        self.groups = groups
        self.checkedAt = checkedAt
        self.asOfCaption = asOfCaption
        self.problem = problem
        self.owner = owner
        self.nextCheckAt = nextCheckAt
        self.waitCaption = waitCaption
        failingSince = failing?.since
        failingReason = failing?.reason
    }

    public var stateValue: State? { State(rawValue: state) }
    public var offReason: OffReason? { offBecause.flatMap(OffReason.init) }

    /// The groups still to be shown at `now`.
    public func groups(at now: Date) -> [SavedResetGroup] {
        groups.filter { $0.endsAt.map { $0 > now } ?? true }
    }

    /// Whether the list can be taken at its word at `now`. A digest nobody
    /// rewrites would go on saying "none".
    public func isKnown(at now: Date) -> Bool {
        stateValue == .known
            && (!groups(at: now).isEmpty || checkedAt.map { Self.isFresh($0, at: now) } ?? false)
    }

    /// The words beside "Saved resets" while there is no answer to go by; nil
    /// in every other state. Never blank, which would look like "none", and
    /// never a time that has passed.
    public func waitLine(at now: Date) -> String? {
        switch stateValue {
        case .waiting where nextCheckAt.map { $0 > now } ?? true: waitCaption ?? Self.notChecked
        case .waiting: Self.notChecked
        case .known: groups(at: now).isEmpty && !isKnown(at: now) ? Self.notChecked : nil
        case .off, .cantCheck, nil: nil
        }
    }

    /// Whether a face has anything to say under the limits.
    public func isShown(at now: Date) -> Bool {
        stateValue == .cantCheck || waitLine(at: now) != nil
            || (stateValue == .known && !groups(at: now).isEmpty)
    }
}

public struct SavedResetGroup: Codable, Sendable, Equatable {
    /// `SavedReset.Kind`: "weekly" | "model" | "session" | "unknown".
    public let kind: String
    /// "weekly reset", "Fable reset", "reset": without a count.
    public let name: String
    /// How many are left, summed. Never how many there ever were.
    public let count: Int
    /// Absent when the vendor names no end.
    public let endsAt: Date?
    /// `SavedReset.Availability`: "now" | "whenLimitFull" | "notNow" |
    /// "notYet". The first two are the person's to use and count as available;
    /// the others are still theirs, held back by the vendor or not started.
    public let availability: String
    /// Present exactly in "notYet".
    public let startsAt: Date?
    /// Completes "It …" and "Each …"; absent when the kind isn't known.
    public let effect: String?
    /// "2 saved Fable resets"
    public let caption: String
    /// "2 Fable", for a line that already says "saved resets"; "2 resets" when
    /// the kind isn't known.
    public let shortCaption: String
    /// "until Feb 14, 10:30"; present exactly when `endsAt` is.
    public let endsCaption: String?
    /// "can't be used right now", "can't be used before Jan 12, 08:00";
    /// present exactly for the ones that don't count.
    public let blockedCaption: String?
    /// "Refills your Fable limit, not your whole week. Can be used once that
    /// limit is full."; absent when there is nothing to say.
    public let detail: String?

    public var isAvailable: Bool { blockedCaption == nil }
}

/// Why the list can't be checked.
public struct SavedResetsProblem: Codable, Sendable, Equatable {
    /// `SavedResetsFailure`: "refused" | "tooOld" | "noVersion" | "offline" |
    /// "signInExpired" | "unreadable" | "notListed" | "notSaved" |
    /// "stillReading".
    public let cause: String
    /// The first failure since the last clear answer.
    public let since: Date
    /// Present while the app waits for a day: refused, no list, or twice in a
    /// row an answer it can't read.
    public let nextTryAt: Date?
    /// "can't check since Thu 14:10", or "no list" where the vendor gives none.
    public let caption: String
    /// "Anthropic refused the request. Next try Sat 14:10."
    public let detail: String
    /// "refused"
    public let shortReason: String
    /// "Last known: 2 Fable resets, until Feb 14, 10:30."; absent when nothing
    /// was, and then nobody can say there is none.
    public let lastKnown: String?
    /// "next try Sat 14:10"; present exactly when `nextTryAt` is.
    public let nextTryCaption: String?

    /// The vendor's answer and no fault: nothing to warn of, and nothing a
    /// person can do.
    public var isNoList: Bool { cause == SavedResetsFailure.notListed.rawValue }
}

/// What the engine knows about one account's saved resets, for the builder.
struct SavedResetsInput {
    let words: SavedResetsWords
    /// Nil while whoever is signed in isn't asked about.
    let owner: String?
    /// Nil when nobody is signed in.
    var standing: SavedResetsSwitch.Standing?
    var answer = SavedResetsLedger.Answer()
    var times: SavedResetsLedger.Times?
    /// Since when the app is asking; nil when it isn't, and then `nextCheckAt`
    /// says when it will.
    var askedSince: Date?
    var nextCheckAt: Date?
    /// `SavedResetsLedger.isStuck`
    var isStuck = false
}

extension SavedResetsStatus {
    /// How long the last list stands before the faces say it can't be checked.
    static let patience: TimeInterval = 86400
    static let agingAfter: TimeInterval = 2 * 3600

    /// Either way round, for a clock that was once ahead.
    static func isFresh(_ checkedAt: Date, at now: Date) -> Bool {
        abs(now.timeIntervalSince(checkedAt)) < patience
    }

    init(
        _ input: SavedResetsInput, now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) {
        guard let owner = input.owner else {
            self.init(
                state: .off,
                offBecause: input.standing == nil ? .noSignIn : input.standing == .turnedOff ? .turnedOff : .notShown)
            return
        }
        let answer = input.answer
        let groups = answer.resets.filter { !$0.isOver(at: now) }.map {
            SavedResetGroup($0, words: input.words, now: now, timeZone: calendar.timeZone, locale: locale)
        }
        let stamp = { (date: Date) in
            UsageFormatting.updatedStamp(
                date, now: now, calendar: calendar, timeZone: calendar.timeZone, locale: locale)
        }
        // With the date once the day of the week would be ambiguous.
        let upcoming = { (date: Date) in
            date.timeIntervalSince(now) < 6 * 86400
                ? stamp(date)
                : UsageFormatting.promotionEnd(date, timeZone: calendar.timeZone, locale: locale)
        }
        let isFresh = answer.checkedAt.map { Self.isFresh($0, at: now) } ?? false
        if !isFresh, let failure = answer.failure, let since = answer.failingSince {
            let next = input.times.flatMap { $0.pausedUntil }.flatMap { $0 > now ? $0 : nil }
            let nextCaption = next.map { "next try \(upcoming($0))" }
            let reason = input.words.reason(failure)
            self.init(
                state: .cantCheck, groups: groups, checkedAt: answer.checkedAt,
                problem: SavedResetsProblem(
                    cause: failure.rawValue, since: since, nextTryAt: next,
                    caption: failure == .notListed ? "no list" : "can't check since \(stamp(since))",
                    detail: [
                        reason.sentence,
                        nextCaption.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." },
                    ].compactMap(\.self).joined(separator: " "),
                    shortReason: reason.short,
                    lastKnown: groups.isEmpty ? nil : "Last known: "
                        + groups.map(\.inASentence).joined(separator: "; ") + ".",
                    nextTryCaption: nextCaption),
                owner: owner)
            return
        }
        // Nobody has asked since: what was there still ends when it ends, but
        // an old "none" may be wrong by now.
        guard let checkedAt = answer.checkedAt, isFresh || !groups.isEmpty else {
            let ahead = { (date: Date) in date > now ? date : nil }
            let again = input.askedSince.flatMap { ahead($0 + TriggerGate.floor) }
            let next = again ?? input.nextCheckAt.flatMap(ahead)
            self.init(
                state: .waiting, owner: owner, nextCheckAt: next,
                waitCaption: again != nil ? Self.checking : next.map { "next check \(upcoming($0))" })
            return
        }
        var failing: (since: Date, reason: String)?
        if input.isStuck, let since = answer.failingSince, let failure = answer.failure {
            failing = (since, input.words.reason(failure).sentence)
        }
        self.init(
            state: .known, groups: groups, checkedAt: checkedAt,
            asOfCaption: now.timeIntervalSince(checkedAt) >= Self.agingAfter
                ? "as of \(stamp(checkedAt))" : nil,
            owner: owner, failing: failing)
    }
}

extension SavedResetGroup {
    init(
        _ reset: SavedReset, words: SavedResetsWords, now: Date, timeZone: TimeZone, locale: Locale
    ) {
        let name = words.name(reset.kind, reset.model)
        let effect = words.effect(reset.kind, reset.model)
        let availability = reset.availability(at: now)
        let startsAt = availability == .notYet ? reset.startsAt : nil
        let stamp = { (date: Date) in
            UsageFormatting.promotionEnd(date, timeZone: timeZone, locale: locale)
        }
        let blocked: String? = switch availability {
        case .now, .whenLimitFull: nil
        case .notNow: "can't be used right now"
        case .notYet: "can't be used before \(startsAt.map(stamp) ?? "it starts")"
        }
        let use = availability == .whenLimitFull
            ? "can be used once \(effect == nil ? "the" : "that") limit is full" : blocked
        let detail = [effect, use].compactMap(\.self)
            .map { $0.prefix(1).uppercased() + $0.dropFirst() + "." }.joined(separator: " ")
        self.init(
            kind: reset.kind.rawValue, name: name, count: reset.count, endsAt: reset.endsAt,
            availability: availability.rawValue, startsAt: startsAt, effect: effect,
            caption: "\(reset.count) saved \(name)\(reset.count == 1 ? "" : "s")",
            shortCaption: name.hasSuffix(" reset")
                ? "\(reset.count) \(name.dropLast(6))"
                : "\(reset.count) \(name)\(reset.count == 1 ? "" : "s")",
            endsCaption: reset.endsAt.map { "until \(stamp($0))" },
            blockedCaption: blocked,
            detail: detail.isEmpty ? nil : detail)
    }

    /// "2 Fable resets, until Feb 14, 10:30"
    public var inASentence: String {
        ["\(count) \(name)\(count == 1 ? "" : "s")", endsCaption].compactMap(\.self)
            .joined(separator: ", ")
    }
}
