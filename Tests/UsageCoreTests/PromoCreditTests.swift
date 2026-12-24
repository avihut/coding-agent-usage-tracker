import Foundation
import Testing

@testable import UsageCore

/// The promotional credit, from the payload to the words. Every filled block
/// here is SYNTHETIC: this app has only ever been sent a null one.
@Suite("Promotional credit")
struct PromoCreditTests {
    private let now = ISO8601DateFormatter().date(from: "2026-12-24T20:00:00Z")!
    private let utc = TimeZone(identifier: "UTC")!
    private let posix = Locale(identifier: "en_US_POSIX")

    private func credit(_ block: String) throws -> PromoCredit? {
        let body = """
            {"limits": [{"kind": "session", "percent": 12}], "iguana_necktie": \(block)}
            """
        let snapshot = try ClaudeProvider().snapshot(
            fromRawUsage: Data(body.utf8), fetchedAt: now, plan: nil, thresholds: .standard)
        // Whatever the block holds, the limits arrive.
        #expect(snapshot.meters.map(\.percent) == [12])
        return snapshot.promoCredit
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    @Test("a filled block: what's left, of how much, until when")
    func filled() throws {
        let response = try UsageResponse.decode(from: loadFixture("promo-credit"))
        let snapshot = MeterBuilder.snapshot(from: response, fetchedAt: now)
        #expect(snapshot.promoCredit == PromoCredit(
            remaining: 75, limit: 100, currency: "USD", endsAt: date("2027-01-09T07:59:00Z")))
        #expect(snapshot.meters.count == 2)
        #expect(snapshot.spendLine == nil)
    }

    @Test("absent, null and the real payloads carry none")
    func none() throws {
        let absent = try UsageResponse.decode(from: Data(#"{"limits": []}"#.utf8))
        #expect(MeterBuilder.promoCredit(from: absent) == nil)
        #expect(try credit("null") == nil)
        let real = try UsageResponse.decode(from: loadFixture("real-2026-08-07"))
        #expect(MeterBuilder.promoCredit(from: real) == nil)
    }

    @Test("what's left follows from what's used when it isn't reported")
    func derived() throws {
        #expect(try credit(#"{"limit_dollars": 100, "used_dollars": 40.5}"#)?.remaining == 59.5)
        // The reported amount wins over the sum.
        #expect(try credit(#"{"limit_dollars": 100, "used_dollars": 40, "remaining_dollars": 50}"#)?
            .remaining == 50)
    }

    @Test("used up but not over is a reported zero, never absent and never below it")
    func spent() throws {
        #expect(try credit(#"{"limit_dollars": 100, "remaining_dollars": 0}"#)?.remaining == 0)
        #expect(try credit(#"{"limit_dollars": 100, "used_dollars": 101}"#)?.remaining == 0)
    }

    @Test("nothing usable shows nothing", arguments: [
        #"{"limit_dollars": null, "used_dollars": null, "remaining_dollars": null}"#,
        #"{"limit_dollars": 0, "remaining_dollars": 0}"#,
        #"{"limit_dollars": 100}"#,
        #"{"remaining_dollars": 75}"#,
        #"{"limit_dollars": 100, "remaining_dollars": 75, "locked_reason": "any_reason"}"#,
        #"{"limit_dollars": 100, "remaining_dollars": 75, "locked_reason": {"code": 1}}"#,
    ])
    func unusable(block: String) throws {
        #expect(try credit(block) == nil)
    }

    @Test("an unreadable block costs neither the limits nor a crash", arguments: [
        "[]", "7", #""soon""#, "true", #"{"limit_dollars": "100", "remaining_dollars": "75"}"#,
        #"{"limit_dollars": {"amount": 100}, "remaining_dollars": [75]}"#,
    ])
    func malformed(block: String) throws {
        #expect(try credit(block) == nil)
    }

    @Test("one unreadable field is missing on its own")
    func partlyMalformed() throws {
        let undated = try credit(#"{"limit_dollars": 100, "remaining_dollars": 75, "resets_at": "someday"}"#)
        #expect(undated == PromoCredit(remaining: 75, limit: 100, endsAt: nil))
        #expect(try credit(#"{"limit_dollars": 100, "remaining_dollars": "?", "used_dollars": 30}"#)?
            .remaining == 70)
    }

    @Test("it ends on its date, and without one it doesn't")
    func ending() {
        let dated = PromoCredit(remaining: 5, limit: 10, endsAt: now)
        #expect(dated.hasEnded(at: now))
        #expect(!dated.hasEnded(at: now.addingTimeInterval(-1)))
        #expect(!PromoCredit(remaining: 5, limit: 10, endsAt: nil).hasEnded(at: now))
    }

    /// Both rebuild the snapshot around its meters.
    @Test("a threshold edit and a carried reset stamp keep the credit")
    func survivesRebuilds() {
        let credit = PromoCredit(remaining: 75, limit: 100, endsAt: now.addingTimeInterval(86400))
        let meter = Meter(
            id: "0", label: "Weekly", percent: 10, resetsAt: nil, level: .normal, rank: 1)
        let snapshot = Snapshot(meters: [meter], fetchedAt: now, promoCredit: credit)
        #expect(snapshot.rebuilt(thresholds: Thresholds(warningPercent: 5)).promoCredit == credit)
        let stamp = now.addingTimeInterval(3600)
        let filled = ResetCarry.fill(
            snapshot,
            samples: [UsageSample(
                t: now.addingTimeInterval(-600), percents: ["Weekly": 10], resets: ["Weekly": stamp])],
            now: now)
        #expect(filled.meters.first?.resetsAt == stamp)
        #expect(filled.promoCredit == credit)
    }

    @Test("the words")
    func phrasing() {
        let credit = PromoCredit(remaining: 75, limit: 100, endsAt: nil)
        #expect(UsageFormatting.creditText(credit) == "$75.00 of $100 left")
        #expect(UsageFormatting.creditShortText(credit) == "$75.00 left")
        #expect(UsageFormatting.creditText(PromoCredit(remaining: 0, limit: 50, endsAt: nil))
            == "$0.00 of $50.00 left")
        #expect(UsageFormatting.creditShortText(
            PromoCredit(remaining: 8, limit: 9, currency: "EUR", endsAt: nil)) == "EUR 8.00 left")
        func ends(_ iso: String) -> String {
            UsageFormatting.endsText(date(iso), now: now, timeZone: utc, locale: posix)
        }
        #expect(ends("2026-12-24T23:20:00Z") == "ends in 3h 20m")
        #expect(ends("2026-12-26T14:00:00Z") == "ends Sat 14:00")
        #expect(ends("2027-01-09T07:59:00Z") == "ends Jan 9")
    }
}
