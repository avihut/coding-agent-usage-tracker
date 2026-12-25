import Foundation

/// One query's answer: `stdout` never carries a trailing newline (the CLI
/// layer appends exactly one, so a caller controls line termination in a
/// single place); `note` is commentary for stderr, in the existing `note()`
/// pattern; `exitCode` is part of the API (spec: 0 ok, 13 no digest — the
/// CLI's own concern, before a `DigestQuery` call happens — 19 bad query,
/// 20 selector matched nothing, 21 stale beyond `--max-age` or
/// `--max-data-age`; `headroom`'s own 24 at or over the cap, 25 a forecast
/// fails `--forecast`, 26 nothing to judge).
public struct QueryOutput: Sendable, Equatable {
    public let stdout: String
    public let note: String?
    public let exitCode: Int32

    public init(stdout: String, note: String? = nil, exitCode: Int32) {
        self.stdout = stdout
        self.note = note
        self.exitCode = exitCode
    }
}

/// The `usage-cli` query grammar over `live-state.json` — one flat noun
/// table, kebab-case field paths, three output registers. A pure enum of
/// static funcs (Swift 6 strict concurrency: no shared mutable state — even
/// the noun/flag vocabularies below are immutable `let` sets, not doors into
/// anything mutable) so the whole surface is headlessly testable: every
/// answer is a deterministic function of its arguments, never of the clock
/// or the filesystem (the CLI target owns both, and hands them in as `now`
/// and `digest`/`rawDigest`).
///
/// Design reference: the approved query-surface artifact the v0.81.0 plan
/// links (§§2-3 for the grammar/registers, per-noun sections for field
/// tables). Where an example there shows a style this codebase doesn't have
/// a formatter for ("2d 4h", "proj. 74% at reset"), THIS file follows the
/// house formatters (`UsageFormatting.duration`/`.money`, pre-phrased
/// captions) instead — the artifact's mockups illustrate shape, not
/// literal output.
public enum DigestQuery {
    static let exitOK: Int32 = 0
    static let exitBadQuery: Int32 = 19
    static let exitNoMatch: Int32 = 20
    static let exitStale: Int32 = 21
    static let exitOverCap: Int32 = 24
    static let exitForecast: Int32 = 25
    static let exitNoData: Int32 = 26
    /// The selected account's first transcript scan hasn't landed: its
    /// activity is ABSENT, never zero (2026-11-21, docs/DAEMON.md "Under
    /// load"). 27 is `DeepQuery.exitScanBusy`.
    static let exitScanning: Int32 = 28

    /// The grammar's own noun vocabulary — `run` below validates argv's
    /// noun position against this set directly (bad-query exit for
    /// anything else); public so a caller can enumerate it without a
    /// second copy of the list.
    public static let nouns: Set<String> = [
        "status", "health", "account", "accounts", "harnesses", "notices", "limits", "limit",
        "headroom", "budget", "spend", "credit", "promotions", "resets",
        "activity", "cost", "models", "model",
        "sessions", "session", "prompt", "get",
    ]

    /// The nouns `--account` (and the provider's home variable) select for:
    /// everything that reads one profile's section or its files. The
    /// provider-level cards (`health`, `notices`), the vendor price list and
    /// `transcript` (its path IS the account) refuse the flag as unknown and
    /// never consult the environment — a status line under an unenrolled
    /// `CLAUDE_CONFIG_DIR` still gets its prices and its health.
    static let accountNouns: Set<String> = [
        "status", "accounts", "account", "limits", "limit", "headroom", "budget", "spend", "credit",
        "promotions", "resets", "activity",
        "cost", "models", "model", "sessions", "session", "prompt", "get", "history", "windows",
    ]

    /// `all`/`background`/`no-background` are M2 deep-verb flags —
    /// registered here, in the ONE shared parser, so `DeepQuery.run`
    /// doesn't duplicate a second grammar. Registration is not
    /// applicability: `rejectInapplicableFlags` below returns them to
    /// exit 19 on every noun that doesn't answer to them, exactly as an
    /// unknown flag exited before M2 — a shipped noun's grammar must not
    /// silently widen because a sibling verb learned a new flag.
    private static let booleanFlags: Set<String> = [
        "json", "raw", "iso", "unix", "relative", "no-color", "header",
        "check", "no-glyph", "tmux", "all", "background", "no-background",
        "no-scan", "all-agents",
    ]
    /// `digest` is recognized-but-inert here: the CLI already consumed it to
    /// choose which file to read. `--provider` NARROWS to one harness since
    /// v0.101.0 (an account noun answers for that harness's focused account,
    /// and a deep verb checks it before reading a vendor's files); on a
    /// provider-level noun it stays inert rather than exiting 19, so every
    /// documented invocation keeps parsing. `last` is the deep list
    /// verbs' count-or-duration flag (`DeepQuery.parseLast`), registered
    /// here for the same one-shared-parser reason as the booleans above;
    /// `cap`, `forecast` and `max-data-age` are `headroom`'s, the last shared
    /// with the nouns that read a measurement (`dataAgeNouns`).
    private static let valueFlags: Set<String> = [
        "max-age", "digest", "provider", "day", "range", "since", "limit",
        "project", "branch", "last", "fields", "account", "max-data-age", "cap", "forecast",
    ]

    /// Which nouns each M2 flag is real for. Everything else gets the
    /// pre-M2 answer — `unknown flag '--x'`, exit 19 — enforced at every
    /// entry point (`run` here, `DeepQuery.run`,
    /// `DeepQuerySessionsCLI.run`), so sharing one parser never loosens a
    /// noun's own grammar. Sorted iteration keeps the reported flag
    /// deterministic when several inapplicable ones appear at once.
    private static let flagOwners: [String: Set<String>] = [
        "all": ["sessions", "session"],
        "background": ["sessions"],
        "no-background": ["sessions"],
        "last": ["windows", "history"],
        "no-scan": ["sessions", "session"],
        // A comma list is legal wherever a single field name is — and only
        // where the noun actually renders one (`multiFieldNouns`).
        "fields": multiFieldNouns,
        "account": accountNouns,
        "max-data-age": dataAgeNouns,
        "cap": ["headroom"],
        "forecast": ["headroom"],
        "all-agents": allAgentsNouns,
    ]

    static func rejectInapplicableFlags(noun: String, parsed: ParsedArgs) -> QueryOutput? {
        for (flag, owners) in flagOwners.sorted(by: { $0.key < $1.key })
        where parsed.flags[flag] != nil && !owners.contains(noun) {
            return badQuery("unknown flag '--\(flag)'")
        }
        return nil
    }

    // MARK: - Entry point

    /// One harness — how every caller ran this before several were metered.
    public static func run(
        arguments: [String], digest: LiveState, rawDigest: Data,
        environment: [String: String], now: Date,
        profiles: [Profile], homes: ProfileSelector.Homes
    ) -> QueryOutput {
        run(
            arguments: arguments, digest: digest, rawDigest: rawDigest, environment: environment,
            now: now, profiles: profiles, homes: [homes])
    }

    /// `profiles` and `homes` are the CLI's to supply — every metered
    /// harness's accounts and home facts (`DeepQuery.storedProfiles(now:)` /
    /// `.storedHomes()`); this function stays a pure function of its
    /// arguments. With the defaults, only the digest's own accounts are
    /// selectable and the environment selects nothing.
    public static func run(
        arguments: [String], digest: LiveState, rawDigest: Data,
        environment: [String: String], now: Date,
        profiles: [Profile] = [], homes: [ProfileSelector.Homes] = []
    ) -> QueryOutput {
        guard let noun = arguments.first else {
            return badQuery("no noun given — \(CommandName.current) <noun> [selector] [field] [flags]")
        }
        guard nouns.contains(noun) else {
            return badQuery("unknown noun '\(noun)'")
        }
        let parsed = parseArgs(Array(arguments.dropFirst()))
        if let error = parsed.error { return badQuery(error) }
        if let rejection = rejectInapplicableFlags(noun: noun, parsed: parsed) { return rejection }

        // Which account answers — decided BEFORE the freshness gate, so
        // `--max-age` and `--max-data-age` judge the view that will be
        // read. `get` walks the re-encoded view when a section was lifted;
        // the focused profile's bytes stay the writer's own.
        let view: ProfileView
        let allAgents = parsed.flags["all-agents"] != nil
        switch allAgents
            ? allAgentsView(parsed: parsed, digest: digest)
            : selectProfile(
                noun: noun, parsed: parsed, environment: environment, digest: digest,
                profiles: profiles, homes: homes)
        {
        case .failure(let output): return output
        case .success(let selected): view = selected
        }
        let digest = view.digest ?? digest
        let rawDigest = view.projected ? ((try? LiveState.encoder().encode(digest)) ?? rawDigest) : rawDigest
        let json = parsed.flags["json"] != nil
        let raw = parsed.flags["raw"] != nil

        // `headroom` prints its answer for EVERY verdict, a stale one
        // included — a refused caller logs why — so it judges the freshness
        // guards itself rather than going silent here.
        if noun == "headroom" {
            return runHeadroom(parsed: parsed, view: view, digest: digest, now: now, json: json, raw: raw)
        }
        switch staleness(parsed: parsed, engine: digest.engine, generatedAt: digest.engine.generatedAt, now: now) {
        case .failure(let output): return output
        case .success(.some):
            // No stderr note here (unlike badQuery/noMatch elsewhere):
            // a prompt recipe re-invokes this on every render (design
            // §15's starship example carries no `2>/dev/null`), and the
            // exit code alone already carries the guard's meaning —
            // the segment should just disappear, not narrate why.
            return QueryOutput(stdout: "", exitCode: exitStale)
        case .success(.none): break
        }

        let calendar = digestCalendar(digest)
        // An account still on its first scan has no activity to answer for —
        // never zeros. An all-agents total carries its own "partial" and
        // "no total yet" rules (its projected view has no marker), while a
        // one-account Mac's all-agents view IS that account's and is guarded.
        if let scanning = unscannedActivity(noun: noun, parsed: parsed, digest: digest) {
            return scanning
        }
        let output = answer(
            noun: noun, parsed: parsed, digest: digest, rawDigest: rawDigest, view: view,
            environment: environment, now: now, calendar: calendar, json: json, raw: raw)
        return allAgents
            ? markingPartial(output, noun: noun, parsed: parsed, digest: digest, json: json, raw: raw)
            : output
    }

    /// The noun's own answer, for whichever view was selected.
    private static func answer(
        noun: String, parsed: ParsedArgs, digest: LiveState, rawDigest: Data, view: ProfileView,
        environment: [String: String], now: Date, calendar: Calendar, json: Bool, raw: Bool
    ) -> QueryOutput {
        switch noun {
        case "status":
            return runStatus(parsed: parsed, digest: digest, now: now, json: json, profileID: view.id)
        case "health": return runHealth(parsed: parsed, digest: digest, now: now, json: json)
        case "account": return runAccount(parsed: parsed, digest: digest, now: now, json: json)
        case "accounts":
            return runAccounts(
                parsed: parsed, digest: digest, now: now, json: json, raw: raw, selectedID: view.id)
        case "harnesses":
            return runHarnesses(parsed: parsed, digest: digest, now: now, json: json, raw: raw)
        case "notices": return runNotices(parsed: parsed, digest: digest, json: json, raw: raw)
        case "limits": return runLimits(parsed: parsed, digest: digest, json: json, raw: raw)
        case "limit": return runLimit(parsed: parsed, digest: digest, now: now, json: json)
        case "budget": return runBudget(parsed: parsed, digest: digest, json: json)
        case "spend": return runSpend(parsed: parsed, digest: digest, json: json)
        case "credit": return runCredit(parsed: parsed, digest: digest, now: now, json: json)
        case "promotions":
            return runPromotions(parsed: parsed, digest: digest, now: now, json: json, raw: raw)
        case "resets":
            return runResets(parsed: parsed, digest: digest, now: now, json: json, raw: raw)
        case "activity":
            return runActivity(
                parsed: parsed, digest: digest, now: now, calendar: calendar, json: json, raw: raw,
                sugarCost: false)
        case "cost":
            return runActivity(
                parsed: parsed, digest: digest, now: now, calendar: calendar, json: json, raw: raw,
                sugarCost: true)
        case "models":
            return runModels(parsed: parsed, digest: digest, now: now, calendar: calendar, json: json, raw: raw)
        case "model":
            return runModel(parsed: parsed, digest: digest, now: now, calendar: calendar, json: json)
        case "sessions":
            return runSessionsList(parsed: parsed, digest: digest, now: now, calendar: calendar, json: json, raw: raw)
        case "session":
            return runSession(parsed: parsed, digest: digest, now: now, calendar: calendar, json: json)
        case "prompt": return runPrompt(parsed: parsed, digest: digest, environment: environment)
        case "get": return runGet(parsed: parsed, rawDigest: rawDigest, digest: digest, json: json)
        default: return badQuery("unknown noun '\(noun)'")
        }
    }

    /// The nouns that read the scan's rollup refuse while the account's
    /// first scan is still running — the digest then carries an empty
    /// rollup (or none), and printing it would be "0 tokens" for an account
    /// that has simply not been counted yet. `sessions`/`session` are
    /// guarded where the CLI actually routes them (`runSessionsList`,
    /// `runSession`), `account`'s token fields in `runAccount`.
    static func unscannedActivity(noun: String, parsed: ParsedArgs, digest: LiveState) -> QueryOutput? {
        guard digest.activityStatus?.isScanning == true else { return nil }
        switch noun {
        case "activity", "cost", "models", "model": return scanningOutput
        case "get":
            // The raw walker reads the top level's empty rollup as 0.
            let head = parsed.positionals.first.flatMap {
                $0.split(whereSeparator: { $0 == "." || $0 == "[" }).first.map(String.init)
            }
            return ["activity", "models", "sessions"].contains(head ?? "") ? scanningOutput : nil
        default: return nil
        }
    }

    static let scanningOutput = QueryOutput(
        stdout: "",
        note: "this account's first transcript scan hasn't finished — no activity yet, not zero; try again shortly",
        exitCode: exitScanning)

    static func isScanning(_ digest: LiveState?) -> Bool {
        digest?.activityStatus?.isScanning == true
    }

    // MARK: - Account selection

    /// The digest as the selected account sees it. `projected` = a section
    /// other than the top level was lifted (so raw bytes must be
    /// re-encoded); `digest` is nil only when the caller had none;
    /// `providerID` is the HARNESS that account belongs to — what a verb
    /// wired for one vendor's files checks before reading any.
    struct ProfileView {
        /// The account's `ProfileKey` — what the person named and what every
        /// message repeats back.
        let id: String
        let digest: LiveState?
        let projected: Bool
        let providerID: String
        /// Its STORAGE id inside that harness — what a directory is named
        /// after. Never the key: `<bundle>/codex/codex/` holds nothing.
        let accountID: String
    }

    /// Shared by every entry point that answers per profile (`run` here,
    /// `DeepQuery.run`, `DeepQuerySessionsCLI.run`). A noun outside
    /// `accountNouns` is never selected for — it answers for the writer's
    /// top level whatever the environment says. An unknown selection is
    /// exit 20 with every known id listed; a profile the store enrolled but
    /// the writer has not published yet is 20 too, worded apart.
    /// Which account a run answers for, before any section is lifted: the
    /// key the person named, its storage id, and its harness. Resolution and
    /// PROJECTION are separate steps because a verb wired for one vendor's
    /// files must refuse on the harness (exit 11) before "that account isn't
    /// in the digest yet" (exit 20) can speak for it.
    struct Account {
        let id: String
        let accountID: String
        let providerID: String
        let source: ProfileSelector.Source
    }

    static func resolveAccount(
        noun: String, parsed: ParsedArgs, environment: [String: String], digest: LiveState?,
        profiles: [Profile], homes: [ProfileSelector.Homes]
    ) -> Outcome<Account> {
        func harness(_ key: String) -> String {
            ProfileSelector.harness(of: key, digest: digest, profiles: profiles)
        }
        func account(_ key: String) -> String {
            (digest?.profiles ?? []).first { $0.id == key }?.accountID
                ?? profiles.first { $0.key == key }?.id
                ?? key
        }
        guard accountNouns.contains(noun) else {
            let id = digest?.focusedProfile ?? Profile.defaultID
            return .success(Account(
                id: id, accountID: account(id), providerID: harness(id), source: .focus))
        }
        switch ProfileSelector.resolve(
            flag: parsed.flags["account"], provider: parsed.flags["provider"],
            environment: environment, digest: digest, profiles: profiles, homes: homes)
        {
        case .failure(let unknown):
            // A selector nobody meters is a miss; an ambiguous name or a
            // contradicted pair is a bad query.
            return .failure(unknown.kind == .noMatch
                ? noMatch(unknown.message) : badQuery(unknown.message))
        case .success(let selection):
            return .success(Account(
                id: selection.id, accountID: account(selection.id),
                providerID: harness(selection.id), source: selection.source))
        }
    }

    /// That account's section lifted onto the top level, when it isn't
    /// already there.
    static func projectAccount(_ account: Account, digest: LiveState?) -> Outcome<ProfileView> {
        guard let digest else {
            return .success(ProfileView(
                id: account.id, digest: nil, projected: false, providerID: account.providerID,
                accountID: account.accountID))
        }
        let focusedID = digest.focusedProfile ?? Profile.defaultID
        if account.id == focusedID {
            return .success(ProfileView(
                id: account.id, digest: digest, projected: false, providerID: account.providerID,
                accountID: account.accountID))
        }
        guard let view = digest.viewing(profile: account.id) else {
            return .failure(noMatch(
                "account \(account.id) is enrolled but not in the digest yet — the engine publishes it within a poll"))
        }
        return .success(ProfileView(
            id: account.id, digest: view, projected: true, providerID: account.providerID,
            accountID: account.accountID))
    }

    static func selectProfile(
        noun: String, parsed: ParsedArgs, environment: [String: String], digest: LiveState?,
        profiles: [Profile], homes: [ProfileSelector.Homes]
    ) -> Outcome<ProfileView> {
        switch resolveAccount(
            noun: noun, parsed: parsed, environment: environment, digest: digest,
            profiles: profiles, homes: homes)
        {
        case .failure(let output): return .failure(output)
        case .success(let account): return projectAccount(account, digest: digest)
        }
    }

    // MARK: - Argument parsing

    struct ParsedArgs {
        var positionals: [String] = []
        var flags: [String: String] = [:]
        var segments: [String] = []
        var error: String?
    }

    /// One pass, flags and positionals interspersed freely (the design's
    /// own examples put flags after every kind of positional). A flag name
    /// outside both vocabularies is a bad query — new flags are added here,
    /// never guessed at by a noun handler.
    static func parseArgs(_ args: [String]) -> ParsedArgs {
        var result = ParsedArgs()
        var index = 0
        while index < args.count {
            let token = args[index]
            guard token.hasPrefix("--") else {
                result.positionals.append(token)
                index += 1
                continue
            }
            let name = String(token.dropFirst(2))
            if name == "segment" {
                guard args.indices.contains(index + 1) else {
                    result.error = "--segment needs a value"
                    return result
                }
                result.segments.append(args[index + 1])
                index += 2
                continue
            }
            if booleanFlags.contains(name) {
                result.flags[name] = ""
                index += 1
                continue
            }
            if valueFlags.contains(name) {
                guard args.indices.contains(index + 1) else {
                    result.error = "--\(name) needs a value"
                    return result
                }
                result.flags[name] = args[index + 1]
                index += 2
                continue
            }
            result.error = "unknown flag '--\(name)'"
            return result
        }
        return result
    }

    /// "90s"/"5m"/"2h"/"7d" — integer magnitude, one unit suffix ("1.5h" is
    /// NOT accepted — `Int`, not `Double`, so the parser can't silently
    /// drift from its own doc comment). Public: M2's `--last`/`--since`
    /// durations reuse this exact grammar.
    public static func parseDuration(_ text: String) -> TimeInterval? {
        guard let unit = text.last else { return nil }
        guard let magnitude = Int(text.dropLast()), magnitude >= 0 else { return nil }
        switch unit {
        case "s": return TimeInterval(magnitude)
        case "m": return TimeInterval(magnitude) * 60
        case "h": return TimeInterval(magnitude) * 3600
        case "d": return TimeInterval(magnitude) * 86400
        default: return nil
        }
    }

    private static func digestCalendar(_ digest: LiveState) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: digest.activity.timeZone) ?? TimeZone(identifier: "UTC")!
        return calendar
    }

    // MARK: - Output helpers

    static func ok(_ stdout: String) -> QueryOutput {
        QueryOutput(stdout: stdout, exitCode: exitOK)
    }

    static func badQuery(_ note: String) -> QueryOutput {
        QueryOutput(stdout: "", note: note, exitCode: exitBadQuery)
    }

    static func noMatch(_ note: String) -> QueryOutput {
        QueryOutput(stdout: "", note: note, exitCode: exitNoMatch)
    }

    /// Single-entity human summaries (a noun+selector's own line, `prompt`)
    /// dim-suffix themselves when the engine says what's on screen isn't
    /// fresh — lists don't (a table of N rows reads as data, not a
    /// headline), and raw/json never do (scripts ask `status stale` or pass
    /// `--max-age` instead of scraping decoration).
    static func withStaleSuffix(_ line: String, digest: LiveState) -> String {
        digest.engine.stale ? "\(line) · stale" : line
    }

    /// The limits fetch's headlines (`status`, `limit <sel>`, `spend` — the
    /// spend line rides that fetch) say "as of …" while the reading is OLD
    /// (`EngineStatus.asOf`) — the writer's own words. Never on cost or
    /// activity lines: those are the transcript scan, current on its own.
    static func withAsOfSuffix(_ line: String, digest: LiveState) -> String {
        digest.engine.asOfCaption.map { "\(line) · \($0)" } ?? line
    }

    // MARK: - Selectors

    enum Selection<T> {
        case found(T)
        case ambiguous([String])
        case none
    }

    /// A resolved value, or the already-built `QueryOutput` to return on
    /// failure — not `Result<T, Error>` (neither `QueryOutput` nor `String`
    /// need to conform to `Error` just to travel through a two-case switch).
    enum Outcome<T> {
        case success(T)
        case failure(QueryOutput)
    }

    /// id · tag (s/w/scoped initial) · label/scoped-model substring ·
    /// `worst` (max forecast.severity, tie → percent) · `next` (soonest
    /// resets-at STAMP — this selector has no `now` to weigh futureness
    /// against, matching the design's own "soonest reset", not a stronger
    /// "future reset" promise). Case-insensitive; exact forms short-circuit
    /// before substring ambiguity is even considered, so "session" never
    /// collides with "Session (5h)".
    static func selectMeter(_ token: String, in meters: [LiveMeter]) -> Selection<LiveMeter> {
        let needle = token.lowercased()
        if let exact = meters.first(where: { $0.id.lowercased() == needle }) { return .found(exact) }
        if let byTag = meters.first(where: { $0.tag.lowercased() == needle }) { return .found(byTag) }
        if needle == "worst" {
            guard let worst = meters.max(by: { lhs, rhs in
                let ls = lhs.forecast?.severity ?? -1, rs = rhs.forecast?.severity ?? -1
                if ls != rs { return ls < rs }
                return (lhs.percent ?? -1) < (rhs.percent ?? -1)
            }) else { return .none }
            return .found(worst)
        }
        if needle == "next" {
            let withReset = meters.filter { $0.resetsAt != nil }
            guard let soonest = withReset.min(by: { $0.resetsAt! < $1.resetsAt! }) else { return .none }
            return .found(soonest)
        }
        let candidates = meters.filter {
            $0.label.lowercased().contains(needle) || ($0.scopedModelName?.lowercased().contains(needle) ?? false)
        }
        switch candidates.count {
        case 0: return .none
        case 1: return .found(candidates[0])
        default: return .ambiguous(candidates.map(\.id))
        }
    }

    /// `latest`/`current` · a 1-based shortlist index · an id prefix.
    static func selectSession(_ token: String, in sessions: [SessionCard]) -> Selection<SessionCard> {
        let needle = token.lowercased()
        if needle == "latest" || needle == "current" {
            guard let first = sessions.first else { return .none }
            return .found(first)
        }
        if let index = Int(token), index >= 1, index <= sessions.count {
            return .found(sessions[index - 1])
        }
        let candidates = sessions.filter { $0.id.lowercased().hasPrefix(needle) }
        switch candidates.count {
        case 0: return .none
        case 1: return .found(candidates[0])
        default: return .ambiguous(candidates.map(\.id))
        }
    }

    /// id · `top` (heaviest — `models` is already heaviest-first) ·
    /// displayName substring.
    static func selectModel(_ token: String, in models: [ModelRow]) -> Selection<ModelRow> {
        let needle = token.lowercased()
        // Rows that span agents (`--all-agents`) can share an id — two
        // agents' `unknown` — so an exact id is ambiguous then, and
        // `agent:id` names one of them.
        func qualified(_ row: ModelRow) -> String { row.agent.map { "\($0):\(row.id)" } ?? row.id }
        let exact = models.filter { $0.id.lowercased() == needle }
        if exact.count == 1 { return .found(exact[0]) }
        if exact.count > 1 { return .ambiguous(exact.map(qualified)) }
        if let named = models.first(where: { $0.agent != nil && qualified($0).lowercased() == needle }) {
            return .found(named)
        }
        if needle == "top" {
            guard let first = models.first else { return .none }
            return .found(first)
        }
        let candidates = models.filter { $0.displayName.lowercased().contains(needle) }
        switch candidates.count {
        case 0: return .none
        case 1: return .found(candidates[0])
        default: return .ambiguous(candidates.map(qualified))
        }
    }

    // MARK: - Ranges

    enum ActivityRange: Equatable {
        case today
        case yesterday
        case day(String)
        case trailing(Int)
        case month
        case year
        case all

        var label: String {
            switch self {
            case .today: return "today"
            case .yesterday: return "yesterday"
            case .day(let key): return key
            case .trailing(let n): return "\(n)d"
            case .month: return "month"
            case .year: return "year"
            case .all: return "all"
            }
        }
    }

    static func parseRange(_ token: String) -> ActivityRange? {
        switch token.lowercased() {
        case "today": return .today
        case "yesterday": return .yesterday
        case "month": return .month
        case "year": return .year
        case "all": return .all
        default: break
        }
        if token.hasSuffix("d"), let n = Int(token.dropLast()), n > 0 { return .trailing(n) }
        if looksLikeDayKey(token) { return .day(token) }
        return nil
    }

    private static func looksLikeDayKey(_ text: String) -> Bool {
        guard text.count == 10 else { return false }
        let chars = Array(text)
        guard chars[4] == "-", chars[7] == "-" else { return false }
        let digits = Set("0123456789")
        for (index, char) in chars.enumerated() where index != 4 && index != 7 {
            guard digits.contains(char) else { return false }
        }
        return true
    }

    /// Day keys inclusive at both ends, compared lexicographically in the
    /// digest's own `activity.timeZone` calendar (plan §1) — never failable:
    /// a `Calendar.date(byAdding:)` miss (essentially impossible for these
    /// small Gregorian offsets) just falls back to `today` rather than
    /// threading a second failure mode through every call site.
    static func resolveWindow(_ range: ActivityRange, now: Date, calendar: Calendar) -> (start: String, end: String) {
        let dayKey = LiveStateBuilder.dayKeyFormatter(calendar: calendar)
        let today = calendar.startOfDay(for: now)
        let todayKey = dayKey.string(from: today)
        switch range {
        case .today:
            return (todayKey, todayKey)
        case .yesterday:
            let y = calendar.date(byAdding: .day, value: -1, to: today) ?? today
            let key = dayKey.string(from: y)
            return (key, key)
        case .day(let key):
            return (key, key)
        case .trailing(let n):
            let start = calendar.date(byAdding: .day, value: -(n - 1), to: today) ?? today
            return (dayKey.string(from: start), todayKey)
        case .month:
            let comps = calendar.dateComponents([.year, .month], from: today)
            let start = calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: 1)) ?? today
            return (dayKey.string(from: start), todayKey)
        case .year:
            let comps = calendar.dateComponents([.year], from: today)
            let start = calendar.date(from: DateComponents(year: comps.year, month: 1, day: 1)) ?? today
            return (dayKey.string(from: start), todayKey)
        case .all:
            // Lexicographic sentinels: every real "yyyy-MM-dd" key sorts
            // strictly between these, so the plain string range-check below
            // just works without a separate "unbounded" branch everywhere.
            return ("0000-00-00", "9999-99-99")
        }
    }

    /// The horizon check is for a CONCRETE single day only (today/yesterday
    /// trivially pass; an explicit date might not) — trailing/calendar
    /// ranges are always valid windows that may simply sum to nothing.
    static func isWithinDaysHorizon(_ dayKey: String, now: Date, calendar: Calendar) -> Bool {
        let formatter = LiveStateBuilder.dayKeyFormatter(calendar: calendar)
        guard let date = formatter.date(from: dayKey) else { return false }
        if date > calendar.startOfDay(for: now) { return false }
        let floor = calendar.startOfDay(for: now.addingTimeInterval(-LiveStateBuilder.daysHorizon))
        return date >= floor
    }

    /// Per-model totals across several `ModelDayRollup`s — the SAME shape
    /// `activity <range> models` and `model[s] --range` both need, so it
    /// lives once. Cost sums only the days that priced this model; a model
    /// unpriced on every matched day stays absent, never $0.
    static func aggregateModels(_ modelDays: [ModelDayRollup]) -> [ModelRow] {
        // Keyed by agent + id: all-agents rows can share an id across agents.
        struct Key: Hashable {
            let agent: String?
            let id: String
        }
        var tallies: [Key: TokenTally] = [:]
        var costs: [Key: [Double]] = [:]
        var identity: [Key: (displayName: String, color: RGBColor)] = [:]
        for day in modelDays {
            for row in day.models {
                let key = Key(agent: row.agent, id: row.id)
                tallies[key, default: TokenTally()].add(row.tally)
                if let cost = row.cost { costs[key, default: []].append(cost) }
                identity[key] = (row.displayName, row.color)
            }
        }
        return tallies.compactMap { key, tally -> ModelRow? in
            guard let identity = identity[key] else { return nil }
            let priced = costs[key] ?? []
            return ModelRow(
                id: key.id, displayName: identity.displayName, color: identity.color, tally: tally,
                cost: priced.isEmpty ? nil : priced.reduce(0, +), agent: key.agent)
        }.sorted {
            // Ties as the section's own rows order them: agent, then id
            // (a per-account row has no agent, so id alone, as ever).
            if $0.tally.total != $1.tally.total { return $0.tally.total > $1.tally.total }
            if $0.agent != $1.agent { return ($0.agent ?? "") < ($1.agent ?? "") }
            return $0.id < $1.id
        }
    }

}
