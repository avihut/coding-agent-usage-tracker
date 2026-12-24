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
