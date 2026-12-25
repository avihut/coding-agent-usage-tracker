import Foundation
import Testing

@testable import UsageCore

/// The promotional credit, a running promotion and saved resets in the digest, `usage-cli
/// credit` and `usage-cli promotions`, over the fourth golden (the Rust TUI
/// decodes it too): two accounts of one harness, the focused one with
/// neither, the other with both and the promotion's notice. Synthetic amounts.
/// `UPDATE_GOLDENS=1 swift test --filter LiveState` rewrites it.
@Suite("LiveState promotional credit")
struct LiveStateCreditTests {
    private let now = DigestQueryTests.iso("2026-12-24T20:00:00Z")
    private let posix = Locale(identifier: "en_US_POSIX")
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private var credit: PromoCredit {
        PromoCredit(remaining: 75, limit: 100, endsAt: DigestQueryTests.iso("2027-01-09T07:59:00Z"))
    }

    private let offer = PromotionTests.offer
    /// The offer as a digest tells it: the forecast's number stays home.
    private var told: Promotion {
        Promotion(label: offer.label, startsAt: offer.startsAt, endsAt: offer.endsAt)
    }
    /// The golden's: one with a sentence, one that is only a sentence, and
    /// that one speaks of a reset.
    private var worded: [Promotion] {
        let source = "Anthropic's words, from Claude Code"
        return [
            Promotion(
                label: offer.label, startsAt: offer.startsAt, endsAt: offer.endsAt,
                words: VendorWords(
                    headline: "More usage and a gift",
                    text: "You get up to 2x usage, plus something to use by Dec 28 at a.example/gift.",
                    source: source)),
            Promotion(
                label: nil, startsAt: offer.startsAt.addingTimeInterval(86400), endsAt: offer.endsAt,
                words: VendorWords(
                    headline: "One more thing for you", text: "A free reset, to use by Dec 28.", source: source)),
        ]
    }

    /// Every kind and every availability, one of them without an end.
    private var saved: SavedResetsStatus {
        let ends = DigestQueryTests.iso("2027-02-14T10:30:00Z")
        return SavedResetsStatus(
            SavedResetsInput(
                words: ClaudeProvider().savedResets!.words, owner: "0123456789abcdef",
                answer: .init(
                    resets: [
                        SavedReset(kind: .weekly, count: 1, endsAt: ends),
                        SavedReset(
                            kind: .model, model: "Fable", count: 2, endsAt: ends, availability: .whenLimitFull),
                        SavedReset(kind: .session, count: 3, endsAt: ends, availability: .notNow),
                        SavedReset(kind: .unknown, count: 1, endsAt: nil),
                    ], checkedAt: DigestQueryTests.iso("2026-12-24T19:58:00Z"))),
            now: now, calendar: utc, locale: posix)
    }

    /// Turned off and on again: no answer, and the hour isn't over.
    private var waiting: SavedResetsStatus {
        SavedResetsStatus(
            SavedResetsInput(
                words: ClaudeProvider().savedResets!.words, owner: "fedcba9876543210",
                nextCheckAt: DigestQueryTests.iso("2026-12-24T20:55:00Z")),
            now: now, calendar: utc, locale: posix)
    }

    private func section(
        _ credit: PromoCredit?, promotions: [Promotion] = [], stale: Bool = false,
        state: DisplayState? = nil, resets: SavedResetsStatus? = nil, now: Date? = nil
    ) -> LiveState {
        let snapshot = Snapshot(
            meters: [
                Meter(
                    id: "1-weekly_all", label: "Weekly · all models", percent: 34,
                    resetsAt: DigestQueryTests.iso("2026-12-28T18:00:00Z"), level: .normal, rank: 1,
                    limitWindow: 7 * 86400),
            ],
            fetchedAt: DigestQueryTests.iso("2026-12-24T19:58:00Z"), promoCredit: credit)
        let provider = ClaudeProvider()
        return LiveStateBuilder.build(
            provider: provider, host: "daemon", pid: 909, appVersion: "0.104.0",
            state: state ?? (stale ? .cached(snapshot, error: .network) : .live(snapshot)),
            predictions: [:],
            samples: [], timeline: [], activity: [], pricing: provider.bundledRates,
            colorLedger: ModelColorLedger(), graceSeconds: ActivityGrace.defaultSeconds,
            activeInterval: 300, paceMultiplier: 1,
            nextPollAt: DigestQueryTests.iso("2026-12-24T20:03:00Z"), backoffUntil: nil,
            apiBudget: nil, promotions: promotions, savedResets: resets, now: now ?? self.now, calendar: utc, locale: posix)
    }

    private func buildFixture() -> LiveState {
        func account(
            _ id: String, _ home: String, order: Int, credit: PromoCredit?, promotions: [Promotion] = [],
            resets: SavedResetsStatus? = nil
        ) -> ProfileSection {
            ProfileSection(
                profile: Profile(
                    id: id, providerID: "claude", home: URL(filePath: "/Users/t/\(home)"), order: order,
                    addedAt: DigestQueryTests.iso("2026-09-01T09:00:00Z")),
                label: "\(id)@example.com", monogram: id.prefix(1).uppercased(), dormant: false,
                lastActivityAt: DigestQueryTests.iso("2026-12-24T19:40:00Z"),
                homeDisplayPath: "~/\(home)", state: section(credit, promotions: promotions, resets: resets))
        }
        var notices = NoticeLedger()
        NoticeDetector.apply(promotions: worded, account: "u|o", now: now, into: &notices, profileID: "ab12cd34")
        return MeteringDigest.compose(
            harnesses: [
                HarnessSection(
                    provider: ClaudeProvider(), recentFiles: 40, activeDays: 9, serviceStatus: nil,
                    notices: notices.pending, outages: []),
            ],
            sections: [
                account("default", ".claude", order: 0, credit: nil, resets: waiting),
                account(
                    "ab12cd34", ".claude-work", order: 1, credit: credit, promotions: worded,
                    resets: saved),
            ],
            focused: "default", pinned: nil, host: "daemon", pid: 909, appVersion: "0.104.0",
            systemAccent: nil, activeInterval: 300, appUpdate: nil,
            nextReprobeAt: DigestQueryTests.iso("2026-12-24T20:10:00Z"), now: now, calendar: utc,
            locale: posix)
    }

    // MARK: - Digest

    @Test("a running credit publishes its amounts and its words")
    func published() throws {
        let status = try #require(section(credit).engine.promoCredit)
        #expect(status.caption == "$75.00 of $100 left")
        #expect(status.shortCaption == "$75.00 left")
        #expect(status.endsCaption == "ends Jan 9")
        #expect(status.credit == credit)
        let undated = section(PromoCredit(remaining: 5, limit: 10, endsAt: nil)).engine.promoCredit
        #expect(undated?.endsCaption == nil)
    }

    @Test("a cached reading stops publishing the credit once it is over")
    func overWhileCached() {
        #expect(section(credit, stale: true).engine.promoCredit != nil)
        #expect(section(credit, stale: true, now: credit.endsAt).engine.promoCredit == nil)
    }

    @Test("each account keeps its own, through the composer and the projection")
    func perAccount() {
        let state = buildFixture()
        #expect(state.engine.promoCredit == nil)
        #expect(state.viewing(profile: "ab12cd34")?.engine.promoCredit?.remaining == 75)
    }

    @Test("an account without one leaves no key behind")
    func absentKey() throws {
        let json = try #require(
            String(data: LiveState.encoder().encode(section(nil)), encoding: .utf8))
        #expect(!json.contains("promoCredit"))
    }

    @Test("the credit golden stays decodable and equal to the crafted state")
    func golden() throws {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/digest/live-state-v1-credit.json")
        let state = buildFixture()
        if ProcessInfo.processInfo.environment["UPDATE_GOLDENS"] != nil {
            try LiveState.encoder().encode(state).write(to: fixtureURL)
        }
        let data = try Data(contentsOf: fixtureURL)
        #expect(try LiveState.decoder().decode(LiveState.self, from: data) == state)
    }

    // MARK: - usage-cli credit

    private func run(_ args: [String], on digest: LiveState, now: Date? = nil) throws -> QueryOutput {
        DigestQuery.run(
            arguments: args, digest: digest, rawDigest: try LiveState.encoder().encode(digest),
            environment: [:], now: now ?? self.now)
    }

    @Test("the line and every field")
    func query() throws {
        let state = section(credit)
        #expect(try run(["credit"], on: state).stdout == "$75.00 of $100 left · ends Jan 9")
        #expect(try run(["credit", "left"], on: state).stdout == "75")
        #expect(try run(["credit", "limit"], on: state).stdout == "100")
        #expect(try run(["credit", "used"], on: state).stdout == "25")
        #expect(try run(["credit", "currency"], on: state).stdout == "USD")
        #expect(try run(["credit", "ends"], on: state).stdout == "2027-01-09T07:59:00Z")
        #expect(try run(["credit", "ends", "--relative"], on: state).stdout == "ends Jan 9")
        #expect(try run(["credit", "--fields", "left,limit"], on: state).stdout == "75\t100")
        #expect(try run(["get", "engine.promoCredit.remaining"], on: state).stdout == "75")
        #expect(try run(["credit"], on: section(credit, stale: true)).stdout.hasSuffix(" · stale"))
        #expect(try run(["credit", "--raw"], on: state).exitCode == 19)
        #expect(try run(["credit", "bogus"], on: state).exitCode == 19)
    }

    @Test("none prints nothing and is still an answer")
    func queryAbsent() throws {
        let state = section(nil)
        for args in [["credit"], ["credit", "left"], ["credit", "ends"]] {
            let out = try run(args, on: state)
            #expect(out.stdout == "")
            #expect(out.exitCode == 0)
            #expect(try run(args + ["--json"], on: state).stdout == "null")
        }
    }

    @Test("a digest nobody has rewritten since the credit ended prints none")
    func queryOver() throws {
        let out = try run(["credit"], on: section(credit), now: credit.endsAt)
        #expect(out.stdout == "")
        #expect(out.exitCode == 0)
    }

    @Test("--account asks the account that has it; spend is untouched")
    func queryAccount() throws {
        let state = buildFixture()
        #expect(try run(["credit"], on: state).stdout == "")
        #expect(try run(["credit", "left", "--account", "ab12cd34"], on: state).stdout == "75")
        #expect(try run(["spend", "--account", "ab12cd34"], on: state).stdout == "")
    }

    // MARK: - Promotions

    @Test("a running promotion publishes its dates and its words, on its own account")
    func promotion() throws {
        let status = try #require(section(nil, promotions: [offer]).engine.promotions?.first)
        #expect(status.promotion == told)
        #expect(status.caption == "Up to 2x usage")
        #expect(status.endsCaption == "ends Jan 4, 00:00")
        let state = buildFixture()
        #expect(state.engine.promotions == nil)
        #expect(state.viewing(profile: "ab12cd34")?.engine.promotions?.map(\.promotion) == worded)
        // The reset alone is worth the dot.
        #expect(state.notices?.indicator == true)
        #expect(state.notices?.items.map(\.title) == ["Claude announced a reset", "More usage and a gift · Claude"])
        #expect(state.notices?.items.map(\.quiet) == [nil, true])
        #expect(state.notices?.items.map(\.note) == ["This app can't see whether you still have it.", nil])
        #expect(state.notices?.items.map(\.resetKey) == [worded[1].words?.resetKey(account: "u|o"), nil])
        #expect(state.notices?.items.last?.detail == "ab12cd34@example.com · Anthropic's words, from Claude Code")
    }

    @Test("none is absent: over, still to come, or an account that can't be used")
    func noPromotion() throws {
        for state in [
            section(nil), section(nil, promotions: [offer], now: offer.endsAt),
            section(nil, promotions: [offer], now: offer.startsAt.addingTimeInterval(-1)),
            section(nil, promotions: [offer], state: .unavailable(.paymentLapsed)),
        ] {
            #expect(state.engine.promotions == nil)
        }
        let json = String(decoding: try LiveState.encoder().encode(section(nil)), as: UTF8.self)
        #expect(!json.contains("promotions"))
    }

    @Test("usage-cli promotions: a line each, and nothing when there are none")
    func promotionQuery() throws {
        let state = section(nil, promotions: [offer])
        #expect(try run(["promotions"], on: state).stdout == "Up to 2x usage · ends Jan 4, 00:00")
        #expect(try run(["promotions", "--raw", "--header"], on: state).stdout
            == "label\tstarts_at\tends_at\nUp to 2x\t2026-12-21T19:00:00Z\t2027-01-04T00:00:00Z")
        let json = { (state: LiveState) in
            try LiveState.decoder().decode(
                [PromotionStatus].self, from: Data(run(["promotions", "--json"], on: state).stdout.utf8))
        }
        #expect(try json(state).map(\.promotion) == [told])
        #expect(try json(section(nil)).isEmpty)
        #expect(try run(["promotions", "x"], on: state).exitCode == 19)
        // None, and a digest nobody has rewritten since the offer ended.
        for out in [
            try run(["promotions"], on: section(nil)), try run(["promotions"], on: state, now: offer.endsAt),
        ] {
            #expect(out.stdout == "" && out.exitCode == 0)
        }
        let account = ["--account", "ab12cd34"]
        #expect(try run(["promotions"] + account, on: buildFixture()).stdout
            == "Up to 2x usage · ends Jan 4, 00:00\nOne more thing for you")
    }

    @Test("the whole sentence is in both --json forms, and nowhere else")
    func sentences() throws {
        let state = buildFixture()
        let sentence = "something to use by Dec 28 at a.example/gift."
        for args in [["promotions", "--account", "ab12cd34"], ["notices"]] {
            #expect(try run(args + ["--json"], on: state).stdout.replacing("\\/", with: "/").contains(sentence))
            #expect(try !run(args, on: state).stdout.contains(sentence))
            #expect(try !run(args + ["--raw"], on: state).stdout.contains(sentence))
        }
    }
}
