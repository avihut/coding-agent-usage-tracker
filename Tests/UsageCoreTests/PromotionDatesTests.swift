import Foundation
import Testing

@testable import UsageCore

/// When offers ran, kept for the forecast.
@Suite("Promotions: dates and the weekly rhythm")
struct PromotionDatesTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "promo-dates-\(UUID().uuidString)")
    }

    @Test("dates outlive the offer, a reload, and its record")
    func kept() {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let offer = PromotionTests.offer, now = PromotionTests.now
        var dates = PromotionDates(directory: dir)
        let first = dates.remember([offer], now: now)
        let again = dates.remember([offer], now: now)
        #expect(first && !again)
        // The record no longer names it.
        dates = PromotionDates(directory: dir)
        dates.remember([], now: offer.endsAt.addingTimeInterval(50 * 86400))
        #expect(PromotionDates(directory: dir).spans == [DateInterval(start: offer.startsAt, end: offer.endsAt)])
        // As old as the oldest sample: nothing left to skip.
        dates.remember([], now: offer.endsAt.addingTimeInterval(57 * 86400))
        #expect(PromotionDates(directory: dir).spans.isEmpty)
    }

    @Test("an offer that hasn't begun isn't a date; a moved end is followed")
    func followed() {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let offer = PromotionTests.offer
        var dates = PromotionDates(directory: dir)
        dates.remember([offer], now: offer.startsAt.addingTimeInterval(-60))
        #expect(dates.spans.isEmpty)
        let longer = Promotion(
            label: "2x", startsAt: offer.startsAt, endsAt: offer.endsAt.addingTimeInterval(86400))
        dates.remember([offer], now: PromotionTests.now)
        dates.remember([longer], now: PromotionTests.now)
        #expect(dates.spans.map(\.end) == [longer.endsAt])
    }

    @Test("the number is kept beside the dates, and follows its record")
    func number() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let offer = PromotionTests.offer, now = PromotionTests.now
        let file = dir.appending(path: "promotions.json")
        // A file from before the number was kept: the dates, and no number.
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"version":1,"spans":[{"startsAt":"2026-12-21T19:00:00Z","endsAt":"2027-01-04T00:00:00Z"}]}"#.utf8)
            .write(to: file)
        var dates = PromotionDates(directory: dir)
        #expect(dates.offers.map(\.multiplier) == [nil] && dates.spans.map(\.start) == [offer.startsAt])
        // The next look at the record fills it in; that alone is a change.
        let filled = dates.remember([offer], now: now)
        let again = dates.remember([offer], now: now)
        #expect(filled && !again)
        #expect(PromotionDates(directory: dir).offers.map(\.multiplier) == [2])
        // An older app finds what it knows where it was.
        let written = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let span = try #require((written["spans"] as? [[String: Any]])?.first)
        #expect(written["version"] as? Int == 1 && Set(span.keys) == ["startsAt", "endsAt", "multiplier"])
        #expect(span["startsAt"] as? String == "2026-12-21T19:00:00Z")
        // Ended early, it was still that offer while it ran.
        dates.remember([], completeAsOf: now, now: now)
        #expect(dates.offers.map(\.multiplier) == [2] && dates.spans.map(\.end) == [now])
        // A label without a plain number takes it away again.
        dates.remember(
            [Promotion(label: "50%", startsAt: offer.startsAt, endsAt: offer.endsAt)], now: now)
        #expect(PromotionDates(directory: dir).offers.map(\.multiplier) == [nil])
    }

    /// The likelier way for a vendor to end an offer early.
    @Test("an offer dropped from a trusted record ends there; listed again, it gets its end back")
    func dropped() {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let offer = PromotionTests.offer, now = PromotionTests.now
        let whole = DateInterval(start: offer.startsAt, end: offer.endsAt)
        let gone = now.addingTimeInterval(86400.4), later = now.addingTimeInterval(3 * 86400)
        let cut = DateInterval(start: offer.startsAt, end: now.addingTimeInterval(86401))
        var dates = PromotionDates(directory: dir)
        dates.remember([offer], completeAsOf: now, now: now)
        #expect(dates.spans == [whole])

        // A record nobody can trust to be complete says nothing.
        dates.remember([], now: gone)
        #expect(dates.spans == [whole])

        let first = dates.remember([], completeAsOf: gone, now: gone)
        let again = dates.remember([], completeAsOf: gone, now: gone)
        #expect(first && !again)
        #expect(dates.spans == [cut])
        // Still gone in the next record: it ended when it was first missed.
        dates = PromotionDates(directory: dir)
        dates.remember([], completeAsOf: later, now: later)
        #expect(dates.spans == [cut])

        dates.remember([offer], completeAsOf: later, now: later)
        #expect(PromotionDates(directory: dir).spans == [whole])
    }

    @Test("a missing offer touches neither one that was over nor one that began since")
    func droppedLeavesOthers() {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = PromotionTests.now
        let offer = { (from: Double, to: Double) in
            Promotion(
                label: "2x", startsAt: now.addingTimeInterval(from * 86400),
                endsAt: now.addingTimeInterval(to * 86400))
        }
        let over = offer(-20, -10), listed = offer(-5, 5), fresh = offer(0, 8)
        var dates = PromotionDates(directory: dir)
        dates.remember([over, listed, fresh], now: now)
        let before = dates.spans
        #expect(before.count == 3)
        // Written before the third began.
        dates.remember([listed], completeAsOf: now.addingTimeInterval(-3600), now: now)
        #expect(dates.spans == before)
    }

    /// A made-up person: 1 point every 2 hours, half that during an offer.
    private func samples(from start: Date, days: Int, offer: DateInterval) -> [UsageSample] {
        var percent = 0.0
        return (0..<(days * 12)).map { step in
            let t = start.addingTimeInterval(Double(step) * 7200)
            if step % 84 == 0 { percent = 0 } else {
                percent += offer.start < t && t <= offer.end ? 0.5 : 1
            }
            let window = (step / 84 + 1) * 84
            return UsageSample(
                t: t, percents: ["Weekly": Int(percent)],
                resets: ["Weekly": start.addingTimeInterval(Double(window) * 7200)])
        }
    }

    @Test("the weekly rhythm is the same with and without an offer in the history")
    func rhythm() throws {
        let start = DigestQueryTests.iso("2026-11-02T00:00:00Z")
        let offer = DateInterval(start: start.addingTimeInterval(28 * 86400), duration: 14 * 86400)
        let samples = samples(from: start, days: 49, offer: offer)
        let usual = try #require(WeeklyProfile.build(
            samples: samples.filter { $0.t <= offer.start }, label: "Weekly"))
        let naive = try #require(WeeklyProfile.build(samples: samples, label: "Weekly"))
        let skipping = try #require(
            WeeklyProfile.build(samples: samples, label: "Weekly", excluding: [offer]))
        let week = { (profile: WeeklyProfile) in profile.globalRatePerHour * 168 }
        #expect(week(naive) < week(usual) * 0.9)
        #expect(abs(week(skipping) - week(usual)) < 1)
        // Skipped days are not watched time either.
        #expect(abs(naive.historySpan - skipping.historySpan - 14 * 86400) <= 7200 * 2)
        #expect(skipping.isReady)
    }
}
