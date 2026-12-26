import Foundation

/// The account's saved limit resets, asked for AS CLAUDE CODE.
///
/// Anthropic gives this list to Claude Code alone; under this app's own name
/// the answer comes without it. So this ONE request carries Claude Code's
/// `User-Agent`, which Anthropic's usage policy doesn't allow. It is on from
/// the start, but never sent for a sign-in before a person was shown the
/// notice that says so, nor once it is off (spec §10, both amendments of
/// 2026-12-25, user-directed). No other request may do this: SwiftLint and
/// guard.sh hold the name to this file.
///
/// It reads and never uses a reset. What isn't in `Grant` below is dropped
/// with the answer, and a grant's id goes no further than `read`.
struct ClaudeSavedResets: SavedResetsSource {
    static let endpoint = URL(
        string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!
    /// How recently a version must have run to be named.
    static let versionAge: TimeInterval = 7 * 86400

    let session: URLSession

    static func userAgent(version: String) -> String { "claude-cli/\(version) (external, cli)" }

    /// The highest version that ran in a terminal here lately. Not the last
    /// one: sessions of several versions are open at once. Only ever one that
    /// was really seen.
    func agentVersion(in sessions: [SessionSummary], now: Date) -> String? {
        sessions.lazy
            .filter { $0.kind == .interactive && now.timeIntervalSince($0.end) <= Self.versionAge }
            .compactMap { $0.agentVersion.flatMap(ClaudeCodeVersion.init) }
            .max()?.text
    }

    func ask(accessToken: String, version: String) async -> SavedResetsOutcome {
        guard ClaudeCodeVersion(version) != nil else { return .failed(.noVersion) }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent(version: version), forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request, delegate: NoRedirects()),
              let http = response as? HTTPURLResponse
        else { return .failed(.offline) }
        switch http.statusCode {
        case 200...299:
            return Self.read(data, now: Date())
        case 401:
            return .signInRefused
        case 403, 429:
            return .failed(
                .refused,
                retryAfter: RetryAfter.seconds(from: http.value(forHTTPHeaderField: "Retry-After")))
        case 500...:
            return .failed(.offline)
        default:
            return .failed(.unreadable)
        }
    }

    /// A redirect would be a second request under this name, to an address
    /// nobody agreed to.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    // MARK: - The answer

    private struct Body: Decodable {
        let block: Block?

        enum CodingKeys: String, CodingKey { case block = "cedar_ember" }
    }

    private struct Block: Decodable {
        let eligible: Bool?
        let ineligibleReason: String?
        let cooldownUntil: String?
        let grants: [Grant]?
        let exhausted: [Spent]?

        enum CodingKeys: String, CodingKey {
            case eligible, grants, exhausted
            case ineligibleReason = "ineligible_reason"
            case cooldownUntil = "cooldown_until"
        }
    }

    /// `type` is left out: it doesn't reliably tell which limits a reset
    /// refills. `clears` does.
    private struct Grant: Decodable {
        /// Compared with `exhausted` and dropped.
        let id: String?
        let clears: [String]
        let left: Int
        let startsAt: Date?
        let endsAt: Date?
        let isPaused: Bool
        let isUnavailable: Bool
        let isUsableNow: Bool
        let needsFullLimit: Bool

        enum CodingKeys: String, CodingKey {
            case id, clears, paused
            case left = "resets_left"
            case startsAt = "starts_at"
            case endsAt = "ends_at"
            case unavailableReason = "unavailable_reason"
            case usableNow = "usable_now"
            case needsFullLimit = "use_requires_limit"
        }

        init(from decoder: any Decoder) throws {
            let grant = try decoder.container(keyedBy: CodingKeys.self)
            id = try? grant.decodeIfPresent(String.self, forKey: .id)
            clears = (try? grant.decodeIfPresent([String].self, forKey: .clears)) ?? []
            left = try grant.decode(Int.self, forKey: .left)
            guard (0...1000).contains(left) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .left, in: grant, debugDescription: "no such count")
            }
            // A date that is there and can't be read could be one that has
            // passed, so it isn't taken for "no end".
            let date = { (key: CodingKeys) throws -> Date? in
                guard let text = try grant.decodeIfPresent(String.self, forKey: key) else { return nil }
                guard let date = FlexibleISO8601.date(from: text) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: key, in: grant, debugDescription: "no such date")
                }
                return date
            }
            startsAt = try date(.startsAt)
            endsAt = try date(.endsAt)
            isPaused = try grant.decodeIfPresent(Bool.self, forKey: .paused) ?? false
            isUnavailable = try grant.contains(.unavailableReason)
                && !grant.decodeNil(forKey: .unavailableReason)
            isUsableNow = try grant.decodeIfPresent(Bool.self, forKey: .usableNow) ?? true
            needsFullLimit = try grant.decodeIfPresent(Bool.self, forKey: .needsFullLimit) ?? false
        }

        var kind: SavedReset.Kind {
            if clears.contains("seven_day") { return .weekly }
            if clears.contains("seven_day_overage_included") { return .model }
            return clears == ["five_hour"] ? .session : .unknown
        }

        func availability(coolingDown: Bool) -> SavedReset.Availability {
            if isPaused || isUnavailable || coolingDown { return .notNow }
            if isUsableNow { return .now }
            return needsFullLimit ? .whenLimitFull : .notNow
        }
    }

    /// One used up, as its id or as a grant that has it.
    private struct Spent: Decodable {
        let id: String?

        private enum CodingKeys: String, CodingKey { case id }

        init(from decoder: any Decoder) {
            id = (try? decoder.singleValueContainer().decode(String.self))
                ?? (try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .id))
        }
    }

    /// "None" only from a list that is there, readable and empty, for an
    /// account that may have one. Everything else is "not known".
    static func read(_ data: Data, now: Date) -> SavedResetsOutcome {
        guard let block = try? JSONDecoder().decode(Body.self, from: data).block else {
            return .failed(.unreadable)
        }
        switch block.ineligibleReason {
        case "surface": return .failed(.refused)
        case "cli_version": return .failed(.tooOld)
        default: break
        }
        guard let isEligible = block.eligible else { return .failed(.unreadable) }
        guard isEligible else { return .failed(.notListed) }
        guard let grants = block.grants else { return .failed(.unreadable) }
        // Eligible, a reason why not, and an empty list: that isn't "none".
        guard block.ineligibleReason == nil || !grants.isEmpty else { return .failed(.notListed) }
        let spent = Set((block.exhausted ?? []).compactMap(\.id))
        let coolingDown = block.cooldownUntil.map {
            FlexibleISO8601.date(from: $0).map { $0 > now } ?? true
        } ?? false
        return .known(SavedReset.merged(grants.compactMap { grant in
            guard grant.left > 0, grant.id.map({ !spent.contains($0) }) ?? true,
                  grant.endsAt.map({ $0 > now }) ?? true
            else { return nil }
            return SavedReset(
                kind: grant.kind, count: grant.left,
                startsAt: grant.startsAt.flatMap { $0 > now ? $0 : nil }, endsAt: grant.endsAt,
                availability: grant.availability(coolingDown: coolingDown))
        }))
    }

    // MARK: - Words

    let words = SavedResetsWords(
        consent: "Once an hour, Agent Usage asks Anthropic for this account's saved resets and"
            + " presents itself as Claude Code. Anthropic's rules don't allow that, and Anthropic"
            + " could limit or close the account for it.",
        onTitle: "Saved resets: on, against Anthropic's rules",
        onText: "Anthropic could limit or close the account for this. Once an hour, Agent Usage asks"
            + " which limit resets are saved for it, and says it is Claude Code, because Anthropic"
            + " tells only Claude Code. The first request goes out 10 minutes after you first see"
            + " this, at the earliest. Turned off, nothing reminds you before a saved reset ends.",
        alertTitle: "Saved resets are on. That has a risk.",
        alertText: "Anthropic doesn't allow how this works and could limit or close the account. Nothing is"
            + " asked until you have seen the notice. Click to read it.",
        withoutIt: "Without this, no reminder comes before a reset expires. The app can then only"
            + " pass on what Claude Code announces, not which resets you have, how many, or until"
            + " when.",
        privacyLine: "api.anthropic.com, once an hour, presenting itself as Claude Code. The version"
            + " it names comes from the transcripts.",
        lookYourself: "Look on Claude's usage page",
        name: { kind, model in
            switch kind {
            case .weekly: "weekly reset"
            case .model: "\(model ?? "model") reset"
            case .session: "session reset"
            case .unknown: "reset"
            }
        },
        effect: { kind, model in
            switch kind {
            case .weekly: "clears your weekly limit"
            case .model: "refills your \(model ?? "model") limit, not your whole week"
            case .session: "clears your 5-hour limit"
            case .unknown: nil
            }
        },
        reason: { failure in
            switch failure {
            case .refused: ("Anthropic refused the request.", "refused")
            case .tooOld: ("Claude Code on this Mac is too old for this. Update it.", "Claude Code too old")
            case .noVersion:
                ("Claude Code hasn't run in a terminal here for 7 days.", "Claude Code not run lately")
            case .offline: ("No connection to Anthropic.", "no connection")
            case .signInExpired: ("The sign-in ran out. Open Claude Code to renew it.", "signed out")
            case .unreadable:
                ("Anthropic's answer has no list this app can read.", "no readable list")
            case .notListed: ("Anthropic gives no list for this account.", "not given for this account")
            case .notSaved:
                ("Agent Usage can't write to its own folder, so it doesn't ask.", "can't write its file")
            case .stillReading:
                ("Agent Usage is still reading Claude Code's sessions.", "still reading sessions")
            }
        })
}

/// "2.1.100" is above "2.1.99". Anything that isn't three plain numbers is no
/// version to name.
struct ClaudeCodeVersion: Comparable {
    let text: String
    private let numbers: [Int]

    init?(_ text: String) {
        guard text.wholeMatch(of: /[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,4}/) != nil else { return nil }
        self.text = text
        numbers = text.split(separator: ".").compactMap { Int($0) }
    }

    static func < (a: Self, b: Self) -> Bool { a.numbers.lexicographicallyPrecedes(b.numbers) }
}
