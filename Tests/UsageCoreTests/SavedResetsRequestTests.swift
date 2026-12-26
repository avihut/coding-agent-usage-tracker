import Foundation
import Testing

@testable import UsageCore

/// The one request that presents itself as Claude Code, and how its answer is
/// read. Every answer here is invented; no real account's is in this repo.
@Suite("Saved resets: request")
struct SavedResetsRequestTests {
    static let now = DigestQueryTests.iso("2027-01-10T08:00:00Z")
    static let marker = "grant-id-that-must-not-travel"

    /// One reset as the vendor describes it; `edit` changes or removes fields.
    static func grant(
        _ clears: [String], left: Int = 1, ends: String? = "2027-02-03T03:30:00Z",
        edit: (inout [String: Any]) -> Void = { _ in }
    ) -> [String: Any] {
        var grant: [String: Any] = [
            "id": "\(marker)-\(clears.joined())", "clears": clears, "resets_left": left, "resets_total": 9,
            "starts_at": "2026-12-01T00:00:00Z", "ends_at": ends ?? NSNull(), "paused": false,
            "unavailable_reason": NSNull(), "usable_now": true, "use_requires_limit": false,
            "type": "\(marker)-type", "label": "\(marker)-label", "arm": "\(marker)-arm",
            "percent_used": ["seven_day": 12], "blocking": [], "gives_back_weekly": true,
        ]
        edit(&grant)
        return grant
    }

    static func answer(_ grants: [[String: Any]], edit: (inout [String: Any]) -> Void = { _ in }) -> Data {
        var block: [String: Any] = [
            "eligible": true, "ineligible_reason": NSNull(), "cooldown_until": NSNull(), "grants": grants,
            "exhausted": [], "next_grant_id": "\(marker)-next", "at_limit": false, "paused_held": false,
            "event_props": ["who": "\(marker)-props"], "weekly_resets_at": "2027-01-12T00:00:00Z",
        ]
        edit(&block)
        return try! JSONSerialization.data(withJSONObject: ["cedar_ember": block])
    }

    private func read(_ grants: [[String: Any]], edit: (inout [String: Any]) -> Void = { _ in }) -> SavedResetsOutcome {
        ClaudeSavedResets.read(Self.answer(grants, edit: edit), now: Self.now)
    }

    private func held(_ grants: [[String: Any]], edit: (inout [String: Any]) -> Void = { _ in }) -> [SavedReset]? {
        guard case .known(let resets) = read(grants, edit: edit) else { return nil }
        return resets
    }

    // MARK: - The request

    private func ask(
        version: String = "2.1.100",
        _ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data, [String: String]?)
    ) async -> SavedResetsOutcome {
        let token = uniqueToken()
        StubURLProtocol.registerWithHeaders(token: token, handler: handler)
        return await ClaudeSavedResets(session: stubbedClient().session)
            .ask(accessToken: token, version: version)
    }

    @Test("one GET to the usage address, under Claude Code's name and the version given")
    func request() async throws {
        let seen = Box<[URLRequest]>([])
        let outcome = await ask { request in
            seen.mutate { $0.append(request) }
            return (200, Self.answer([]), nil)
        }
        #expect(outcome == .known([]))
        let request = try #require(seen.value.first)
        #expect(seen.value.count == 1)
        #expect(request.httpMethod == "GET" && request.httpBody == nil && request.httpBodyStream == nil)
        #expect(request.url?.host() == "api.anthropic.com" && request.url?.path() == "/api/oauth/usage")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "claude-cli/2.1.100 (external, cli)")
    }

    @Test("a made-up version is never sent", arguments: ["", "2.1", "latest", "2.1.100-beta", "2.1.1 x", "1.2.3.4"])
    func noVersion(version: String) async {
        let outcome = await ask(version: version) { _ in
            Issue.record("it asked")
            return (200, Data(), nil)
        }
        #expect(outcome == .failed(.noVersion))
    }

    @Test("a refusal is refused, a server's trouble is no connection, and neither is none")
    func failures() async {
        #expect(await ask { _ in (403, Data(), nil) } == .failed(.refused))
        #expect(await ask { _ in (429, Data(), ["Retry-After": "90000"]) }
            == .failed(.refused, retryAfter: 90000))
        #expect(await ask { _ in (401, Data(), nil) } == .signInRefused)
        #expect(await ask { _ in (503, Data(), nil) } == .failed(.offline))
        #expect(await ask { _ in throw URLError(.notConnectedToInternet) } == .failed(.offline))
        #expect(await ask { _ in (302, Data(), ["Location": "https://api.anthropic.com/x"]) }
            == .failed(.unreadable))
        #expect(await ask { _ in (404, Data(), nil) } == .failed(.unreadable))
    }

    // MARK: - The version

    private func session(_ version: String?, days: Double, kind: SessionKind = .interactive) -> SessionSummary {
        let end = Self.now.addingTimeInterval(-days * 86400)
        return SessionSummary(
            id: UUID().uuidString, title: "t", projectPath: nil, gitBranch: nil, agentVersion: version,
            kind: kind, start: end.addingTimeInterval(-60), end: end, activeSeconds: 60, prompts: 1,
            apiCalls: 1, toolCalls: 0, subagentCount: 0, compactions: 0, models: [:])
    }

    @Test("the highest version seen in a terminal in the last 7 days, compared as numbers")
    func version() {
        let source = ClaudeSavedResets(session: .shared)
        let pick = { source.agentVersion(in: $0, now: Self.now) }
        // The newest session isn't the newest version, and 100 is above 99.
        #expect(pick([session("2.1.99", days: 0), session("2.1.100", days: 6.9), session("2.1.9", days: 1)])
            == "2.1.100")
        #expect(pick([session("2.1.99", days: 1), session("3.0.0", days: 7.1)]) == "2.1.99")
        #expect(pick([session("9.9.9", days: 1, kind: .background)]) == nil)
        #expect(pick([session(nil, days: 1), session("nightly", days: 1)]) == nil)
        #expect(pick([]) == nil)
    }

    // MARK: - Kinds

    @Test("what a reset clears says what it is, never its `type`")
    func kinds() throws {
        let kinds = { (clears: [String]) in held([Self.grant(clears)])?.map(\.kind) }
        #expect(kinds(["seven_day"]) == [.weekly])
        #expect(kinds(["five_hour", "seven_day", "seven_day_overage_included"]) == [.weekly])
        #expect(kinds(["seven_day_overage_included"]) == [.model])
        #expect(kinds(["five_hour"]) == [.session])
        #expect(kinds(["something_new"]) == [.unknown])
        #expect(kinds([]) == [.unknown])
        #expect(kinds(["five_hour", "something_new"]) == [.unknown])
    }

    @Test("a model's reset takes the name of the one model with a weekly limit, or says nothing")
    func modelName() {
        func meter(_ model: String?, window: TimeInterval = 7 * 86400) -> Meter {
            Meter(
                id: "\(model ?? "all")", label: "l", percent: 1, resetsAt: nil, level: .normal, rank: 1,
                limitWindow: window, scopedModelName: model)
        }
        let answer = SavedResetsOutcome.known([
            SavedReset(kind: .model, count: 1, endsAt: nil), SavedReset(kind: .weekly, count: 3, endsAt: nil),
        ])
        #expect(answer.naming(models: [meter(nil), meter("Fable")]) == .known([
            SavedReset(kind: .model, model: "Fable", count: 1, endsAt: nil),
            SavedReset(kind: .weekly, count: 3, endsAt: nil),
        ]))
        for meters in [[meter(nil)], [meter("Fable"), meter("Sonnet")], [meter("Fable", window: 18000)]] {
            #expect(answer.naming(models: meters) == .known([
                SavedReset(kind: .unknown, count: 1, endsAt: nil),
                SavedReset(kind: .weekly, count: 3, endsAt: nil),
            ]))
        }
    }

    // MARK: - Counting

    @Test("the count is the sum of what is left, one entry per kind and end, soonest first")
    func counting() throws {
        let resets = try #require(held([
            Self.grant(["five_hour"], left: 2, ends: nil),
            Self.grant(["seven_day"], left: 3, ends: "2027-02-20T00:00:00Z"),
            Self.grant(["seven_day"], left: 2, ends: "2027-02-20T00:00:41Z"),
            Self.grant(["seven_day"], left: 1, ends: "2027-02-01T00:00:00Z"),
        ]))
        #expect(resets.map(\.kind) == [.weekly, .weekly, .session])
        #expect(resets.map(\.count) == [1, 5, 2])
        #expect(resets.last?.endsAt == nil)
    }

    @Test("used up, over: gone; not started: kept, and not usable yet")
    func notHeld() throws {
        #expect(held([Self.grant(["seven_day"], left: 0)]) == [])
        #expect(held([Self.grant(["seven_day"], ends: "2027-01-10T08:00:00Z")]) == [])
        let gone = Self.grant(["seven_day"]) { $0["id"] = "spent" }
        #expect(held([gone]) { $0["exhausted"] = ["spent"] } == [])
        #expect(held([gone]) { $0["exhausted"] = [["id": "spent"]] } == [])
        #expect(held([gone]) { $0["exhausted"] = [["other": 1], 7] }?.count == 1)
        let later = try #require(held([
            Self.grant(["five_hour"]) { $0["starts_at"] = "2027-01-11T08:00:00Z" },
        ])?.first)
        #expect(later.availability(at: Self.now) == .notYet)
        #expect(later.availability(at: Self.now.addingTimeInterval(86400)) == .now)
        #expect(!later.isOver(at: Self.now.addingTimeInterval(86400)))
        #expect(later.isOver(at: DigestQueryTests.iso("2027-02-03T03:30:00Z")))
    }

    @Test("still theirs but not usable now is told apart, never dropped")
    func availability() {
        let availability = { (edit: @escaping (inout [String: Any]) -> Void) in
            held([Self.grant(["seven_day"], edit: edit)])?.map(\.availability)
        }
        #expect(availability { _ in } == [.now])
        #expect(availability { $0["usable_now"] = false; $0["use_requires_limit"] = true } == [.whenLimitFull])
        #expect(availability { $0["usable_now"] = false } == [.notNow])
        #expect(availability { $0["paused"] = true } == [.notNow])
        #expect(availability { $0["unavailable_reason"] = "\(Self.marker)-reason" } == [.notNow])
        #expect(availability {
            $0["usable_now"] = false; $0["use_requires_limit"] = true; $0["paused"] = true
        } == [.notNow])
        let cooling = { (until: String) in
            held([Self.grant(["five_hour"])]) { $0["cooldown_until"] = until }?.map(\.availability)
        }
        #expect(cooling("2027-01-10T09:00:00Z") == [.notNow])
        #expect(cooling("2027-01-10T07:00:00Z") == [.now])
        #expect(cooling("soon") == [.notNow])
    }

    // MARK: - Known and not known

    @Test("only a clear, readable list may say none")
    func unclear() {
        #expect(read([]) == .known([]))
        #expect(read([]) { $0["eligible"] = false; $0["ineligible_reason"] = "surface" } == .failed(.refused))
        #expect(read([]) { $0["ineligible_reason"] = "cli_version" } == .failed(.tooOld))
        let unreadable: [(inout [String: Any]) -> Void] = [
            { $0["eligible"] = nil }, { $0["grants"] = nil }, { $0["grants"] = "none" },
        ]
        for edit in unreadable { #expect(read([], edit: edit) == .failed(.unreadable)) }
        // An answer: this account has no list.
        #expect(read([]) { $0["eligible"] = false } == .failed(.notListed))
        #expect(read([]) { $0["eligible"] = false; $0["grants"] = nil } == .failed(.notListed))
        #expect(read([]) { $0["eligible"] = false; $0["ineligible_reason"] = "new" } == .failed(.notListed))
        #expect(read([]) { $0["ineligible_reason"] = "new" } == .failed(.notListed))
        let broken: [(inout [String: Any]) -> Void] = [
            { $0["resets_left"] = nil }, { $0["resets_left"] = "2" }, { $0["resets_left"] = 100_000 },
            { $0["resets_left"] = -1 },
            { $0["ends_at"] = "in spring" }, { $0["starts_at"] = 5 }, { $0["paused"] = "no" },
        ]
        for edit in broken {
            #expect(read([Self.grant(["seven_day"], edit: edit)]) == .failed(.unreadable))
        }
        for text in ["", "[]", "{}", #"{"cedar_ember":null}"#, #"{"cedar_ember":[]}"#, "<html>"] {
            #expect(ClaudeSavedResets.read(Data(text.utf8), now: Self.now) == .failed(.unreadable))
        }
    }

    @Test("a field nobody listed gets nowhere, and neither does an id")
    func nothingElse() throws {
        let resets = try #require(held([Self.grant(["seven_day"]), Self.grant(["novel"])]))
        let text = String(decoding: try JSONEncoder().encode(resets), as: UTF8.self) + "\(resets)"
        #expect(!text.contains(Self.marker) && !text.contains("novel"))
    }
}
