import CryptoKit
import Foundation

/// When each sign-in's saved resets were asked for, and what the answer was.
/// Per SIGN-IN, not per folder: two folders with one sign-in share the hour
/// and the answer. One writer, the engine host, like the notices beside it.
///
/// Two files, because they end differently. `resets-request.json` outlives the
/// switch (`SavedResetsSwitch`), so turning it off and on can't beat the hour;
/// `saved-resets.json` goes with it.
@MainActor
public final class SavedResetsLedger {
    /// Never two requests for a sign-in closer than this.
    static let spacing: TimeInterval = 3600
    /// How long a refusal keeps it quiet, at the least. No list for the account
    /// and an answer that can't be read twice in a row, too.
    nonisolated static let pause: TimeInterval = 86400
    /// Failing for this long without a break, asking is stuck.
    static let stuckAfter: TimeInterval = 2 * 3600
    /// Nobody tried for this long: a break. Longer than two tries ever lie
    /// apart, or the slowest pace would never count as failing.
    static let breakAfter = max(AdaptiveCadence.maxActiveInterval, AdaptiveCadence.backoffCeiling) + 3600

    struct Times: Codable, Equatable, Sendable {
        var askedAt: Date
        var pausedUntil: Date?
        /// A refused token nobody has explained yet.
        var signInRefusedAt: Date?
        /// The last answer couldn't be read. One more, and it is asked for only
        /// once a day until one can: it won't get better within the hour.
        var wasUnreadable: Bool?
    }

    struct Answer: Codable, Equatable, Sendable {
        var resets: [SavedReset] = []
        /// The last clear answer.
        var checkedAt: Date?
        /// The first failure since then, and the newest one's cause.
        var failingSince: Date?
        var failure: SavedResetsFailure?
        /// The last clear answer with a reset the one before it didn't have.
        var newAt: Date?
    }

    private struct File<Entry: Codable>: Codable {
        var version = 1
        var accounts: [String: Entry]
    }

    private let timesURL: URL
    private let answersURL: URL
    private(set) var times: [String: Times]
    private(set) var answers: [String: Answer]
    /// The times were there and couldn't be read: they may say "a minute ago".
    private var heldUntil: Date?
    /// Each sign-in's unbroken run of tries in vain. Not stored, and
    /// `breakAfter` without one begins a new run: a failure from before the
    /// Mac was closed on Friday says nothing about Monday.
    private var failing: [String: (since: Date, last: Date)] = [:]
    /// Whose request is out right now.
    private(set) var asking: Set<String> = []
    /// The time to read the notice, by a clock that nobody can set: the Mac's
    /// own can be put right in the middle of it. Not stored.
    private var reading: [String: (from: Date, until: TimeInterval)] = [:]
    /// That clock, in seconds. It runs on while the Mac sleeps.
    var steady: () -> TimeInterval = { (ContinuousClock.now - SavedResetsLedger.launch) / .seconds(1) }
    nonisolated private static let launch = ContinuousClock.now

    init(directory: URL, now: Date = Date()) {
        timesURL = directory.appending(path: "resets-request.json")
        answersURL = directory.appending(path: "saved-resets.json")
        let loaded: [String: Times]? = Self.load(timesURL)
        times = loaded ?? [:]
        answers = Self.load(answersURL) ?? [:]
        if loaded == nil, FileManager.default.fileExists(atPath: timesURL.path) {
            heldUntil = now + Self.spacing
        }
    }

    /// A sign-in in these files and in the digest: the same for the same one,
    /// and no way back to the account.
    nonisolated public static func owner(of identityKey: String) -> String {
        SHA256.hash(data: Data("saved-resets\n\(identityKey)".utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Asking

    /// The switch says that this sign-in's wait ends at `from`. A date that
    /// moved with the Mac's clock is still the same wait.
    func noteReading(_ owner: String, until from: Date, at now: Date) {
        let running = reading[owner].flatMap { $0.until > steady() ? $0.until : nil }
        reading[owner] = (from, running ?? steady() + from.timeIntervalSince(now))
    }

    /// `from`, or later if the Mac's clock was put forward since. Another date
    /// is a person's own click, and then there is no wait.
    private func readingEnds(_ owner: String, from: Date?, at now: Date) -> Date? {
        guard let from, let wait = reading[owner], wait.from == from else { return from }
        let left = wait.until - steady()
        return left > 1 && now + left > from + 1 ? now + left : from
    }

    /// `from` is the switch's own date (`SavedResetsSwitch.Standing`).
    func mayAsk(_ owner: String, from: Date?, at now: Date) -> Bool {
        followClock(owner, at: now)
        return soonest(owner, from: from, at: now).map { now >= $0 } ?? true
    }

    /// When the time to read the notice, the hour, a pause and unreadable
    /// times are all over; nil when nothing holds the request back. For the
    /// digest too, so it changes nothing, and reckons with a clock set back as
    /// `followClock` does.
    func soonest(_ owner: String, from: Date?, at now: Date) -> Date? {
        let known = times[owner]
        let ahead = max(0, known?.askedAt.timeIntervalSince(now) ?? 0)
        return [
            readingEnds(owner, from: from, at: now), heldUntil, known.map { $0.askedAt - ahead + Self.spacing },
            known?.pausedUntil.map { $0 - ahead },
        ].compactMap(\.self).max()
    }

    /// Asked "in the future": the clock was set back. What is left of the hour
    /// and of a pause counts from now, so that it neither ends early nor lasts
    /// until a date that was never right.
    private func followClock(_ owner: String, at now: Date) {
        guard let ahead = times[owner]?.askedAt.timeIntervalSince(now), ahead > 0 else { return }
        change(times: owner) {
            $0.askedAt = now
            $0.pausedUntil? -= ahead
            $0.signInRefusedAt? -= ahead
        }
    }

    /// Whether the app has tried in vain for a while, so that the last clear
    /// answer can't be renewed. Not true just because nobody has tried.
    func isStuck(_ owner: String, at now: Date) -> Bool {
        if let paused = times[owner]?.pausedUntil, now < paused {
            return answers[owner]?.failingSince.map { now.timeIntervalSince($0) >= Self.stuckAfter } ?? false
        }
        guard let run = failing[owner] else { return false }
        return run.last.timeIntervalSince(run.since) >= Self.stuckAfter
            && abs(now.timeIntervalSince(run.last)) < Self.breakAfter
    }

    private func noteInVain(_ owner: String, at now: Date) {
        let run = failing[owner].flatMap { abs(now.timeIntervalSince($0.last)) < Self.breakAfter ? $0 : nil }
        failing[owner] = (since: run?.since ?? now, last: now)
    }

    /// Written down BEFORE anything is sent, so that a crash or a restart
    /// can't ask twice. False when it couldn't be, and then nothing is sent.
    func begin(_ owner: String, at now: Date) -> Bool {
        let before = times
        times[owner] = Times(askedAt: now, wasUnreadable: before[owner]?.wasUnreadable)
        guard save(times, to: timesURL) else {
            times = before
            fail(.notSaved, for: owner, at: now)
            return false
        }
        asking.insert(owner)
        return true
    }

    /// The request that `begin` allowed is over, whatever came of it.
    func finish(_ owner: String) { asking.remove(owner) }

    func land(_ outcome: SavedResetsOutcome, for owner: String, at now: Date) {
        rest(after: outcome, for: owner, at: now)
        switch outcome {
        case .known(let resets):
            failing[owner] = nil
            change(answer: owner) {
                let isNew = SavedReset.isMore(in: resets, than: $0.resets)
                $0 = Answer(resets: resets, checkedAt: now, newAt: isNew ? now : $0.newAt)
            }
        case .failed(let failure, _): fail(failure, for: owner, at: now)
        case .signInRefused: fail(.refused, for: owner, at: now)
        }
    }

    /// The part of an answer that holds whatever became of the switch while
    /// the request was out: a refusal is a refusal.
    func rest(after outcome: SavedResetsOutcome, for owner: String, at now: Date) {
        switch outcome {
        case .failed(let failure, let retryAfter) where failure.stopsAsking:
            change(times: owner) {
                $0.pausedUntil = now + max(Self.pause, retryAfter ?? 0)
                $0.wasUnreadable = nil
            }
        case .failed(.unreadable, _):
            change(times: owner) {
                if $0.wasUnreadable == true { $0.pausedUntil = now + Self.pause }
                $0.wasUnreadable = true
            }
        case .known:
            change(times: owner) { $0.wasUnreadable = nil }
        case .signInRefused:
            change(times: owner) { $0.signInRefusedAt = now }
        case .failed:
            break
        }
    }

    /// How the account's ordinary request went. It explains a refused token,
    /// it says why there is nothing to ask with, and a 429 soon after ours is
    /// taken as ours to answer for.
    func noteOrdinary(_ error: UsageError?, for owner: String, at now: Date) {
        if let refusedAt = times[owner]?.signInRefusedAt {
            if error == nil {
                // The same token was good for the limits: ours was refused.
                change(times: owner) {
                    $0.signInRefusedAt = nil
                    $0.pausedUntil = refusedAt + Self.pause
                }
                fail(.refused, for: owner, at: now)
            } else if error == .signInExpired {
                change(times: owner) { $0.signInRefusedAt = nil }
            }
        }
        switch error {
        case nil, .noLocalData, .agentTimedOut, .agentOutputUnreadable, .agentCommandFailed:
            break
        case .rateLimited:
            if let asked = times[owner]?.askedAt, now.timeIntervalSince(asked) < Self.spacing {
                change(times: owner) { $0.pausedUntil = max($0.pausedUntil ?? .distantPast, now + Self.pause) }
            }
            fail(.refused, for: owner, at: now)
        case .paymentLapsed:
            fail(.refused, for: owner, at: now)
        case .noCredentials, .keychainDenied, .credentialsUnreadable, .signInExpired:
            fail(.signInExpired, for: owner, at: now)
        case .network, .http:
            fail(.offline, for: owner, at: now)
        case .schema:
            fail(.unreadable, for: owner, at: now)
        }
    }

    func fail(_ failure: SavedResetsFailure, for owner: String, at now: Date) {
        noteInVain(owner, at: now)
        let isPaused = times[owner]?.pausedUntil.map { now < $0 } ?? false
        change(answer: owner) {
            $0.failingSince = $0.failingSince ?? now
            // What stopped it is why there is no list until the pause is over,
            // whatever becomes of the connection meanwhile.
            if isPaused, let stopped = $0.failure, stopped.stopsAsking || stopped == .unreadable,
               !failure.stopsAsking { return }
            $0.failure = failure
        }
    }

    /// Every other answer is deleted: of a switch that is off, and of a sign-in
    /// nobody has seen here for long.
    func keep(where isKept: (_ owner: String, _ lastTried: Date) -> Bool) {
        let kept = answers.filter { owner, answer in
            isKept(owner, max(answer.checkedAt ?? .distantPast, answer.failingSince ?? .distantPast))
        }
        guard kept.count != answers.count else { return }
        answers = kept
        if kept.isEmpty {
            try? FileManager.default.removeItem(at: answersURL)
        } else {
            _ = save(kept, to: answersURL)
        }
    }

    // MARK: - Files

    private func change(answer owner: String, _ edit: (inout Answer) -> Void) {
        var answer = answers[owner] ?? Answer()
        edit(&answer)
        guard answer != answers[owner] else { return }
        answers[owner] = answer
        _ = save(answers, to: answersURL)
    }

    private func change(times owner: String, _ edit: (inout Times) -> Void) {
        guard var entry = times[owner] else { return }
        edit(&entry)
        guard entry != times[owner] else { return }
        times[owner] = entry
        _ = save(times, to: timesURL)
    }

    /// For the command, which has no ledger of its own. A file that can't be
    /// read may hold anything.
    nonisolated static func wasNeverAsked(_ owner: String, in directory: URL) -> Bool {
        let url = directory.appending(path: "resets-request.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        let times: [String: Times]? = load(url)
        return times.map { $0[owner] == nil } ?? false
    }

    nonisolated private static func load<Entry: Codable>(_ url: URL) -> [String: Entry]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url))
            .flatMap { try? decoder.decode(File<Entry>.self, from: $0) }?.accounts
    }

    private func save<Entry: Codable>(_ accounts: [String: Entry], to url: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(File(accounts: accounts)).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }
}
