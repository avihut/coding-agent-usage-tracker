import Foundation
import Testing

@testable import UsageCore

/// "It's on" and "it ends soon": once per account and offer, whatever
/// happens to the app or the record in between.
@Suite("Promotions: notices")
struct PromotionNoticeTests {
    private let offer = PromotionTests.offer
    private let now = PromotionTests.now
    private let hour: TimeInterval = 3600

    private func apply(
        _ promotions: [Promotion], at now: Date, to ledger: inout NoticeLedger, profile: String = "default"
    ) -> Bool {
        NoticeDetector.apply(promotions: promotions, now: now, into: &ledger, profileID: profile)
    }

    private func card(_ ledger: NoticeLedger, at now: Date, labels: [String: String] = [:]) -> NoticesCard {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        return NoticePhrasing.card(
            pending: ledger.pending, serviceName: "Claude", accountLabels: labels, now: now,
            calendar: calendar, locale: Locale(identifier: "en_US_POSIX"))
    }

    @Test("one while it runs, one a day before the end, both gone after it")
    func lifecycle() {
        var ledger = NoticeLedger()
        // First seen halfway: the words never claim it just began.
        let first = apply([offer], at: now, to: &ledger)
        let again = apply([offer], at: now.addingTimeInterval(hour), to: &ledger)
        #expect(first && !again)
        #expect(card(ledger, at: now).items.map(\.title) == ["Up to 2x usage · Claude"])
        #expect(card(ledger, at: now).items.first?.detail == "Runs until Jan 4, 13:00.")

        let late = offer.endsAt.addingTimeInterval(-24 * hour)
        _ = apply([offer], at: late.addingTimeInterval(-1), to: &ledger)
        #expect(ledger.notices.count == 1)
        _ = apply([offer], at: late, to: &ledger)
        _ = apply([offer], at: late.addingTimeInterval(hour), to: &ledger)
        let items = card(ledger, at: late).items
        #expect(items.map(\.title) == ["Up to 2x usage ends soon · Claude", "Up to 2x usage · Claude"])
        #expect(items.first?.detail == "Ends Jan 4, 13:00.")
        #expect(card(ledger, at: offer.endsAt).items.isEmpty)
    }

    @Test("no menu bar dot, and another notice still lights it")
    func quiet() {
        var ledger = NoticeLedger()
        _ = apply([offer], at: now, to: &ledger)
        let alone = card(ledger, at: now)
        #expect(alone.pendingCount == 1 && !alone.indicator)
        #expect(alone.items.first?.quiet == true && alone.items.first?.dismissable == true)
        ledger.record(Notice(
            id: Notice.resetID(at: now), kind: "reset", occurredAt: now, endedAt: now, recordedAt: now), now: now)
        #expect(card(ledger, at: now).indicator)
    }

    @Test("dismissed stays dismissed after a restart, and past the month other rows are kept")
    func once() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "promo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let long = Promotion(
            label: "2x", startsAt: now, endsAt: now.addingTimeInterval(80 * 86400))
        var ledger = NoticeLedger(directory: dir)
        _ = apply([long], at: now, to: &ledger)
        ledger.dismiss(id: Notice.promotionID(profileID: "default", startsAt: now), at: now)
        ledger = NoticeLedger(directory: dir)
        let later = now.addingTimeInterval(60 * 86400)
        // Recording anything prunes.
        ledger.record(Notice(id: "x", kind: "reset", occurredAt: later, recordedAt: later), now: later)
        _ = apply([long], at: later, to: &ledger)
        #expect(ledger.pending.map(\.id) == ["x"])
    }

    @Test("first seen in its last hours, only the end is news")
    func lateSight() {
        var ledger = NoticeLedger()
        _ = apply([offer], at: offer.endsAt.addingTimeInterval(-hour), to: &ledger)
        #expect(ledger.notices.map(\.kind) == ["promotionEnding"])
        // A short offer is about to end in its last quarter.
        let day = Promotion(label: "2x", startsAt: now, endsAt: now.addingTimeInterval(24 * hour))
        #expect(NoticeDetector.endingAt(day) == now.addingTimeInterval(18 * hour))
    }

    @Test("an extended offer isn't announced again, and gets its own ending")
    func extended() {
        var ledger = NoticeLedger()
        _ = apply([offer], at: now, to: &ledger)
        let late = offer.endsAt.addingTimeInterval(-hour)
        _ = apply([offer], at: late, to: &ledger)
        let longer = Promotion(
            label: offer.label, startsAt: offer.startsAt, endsAt: offer.endsAt.addingTimeInterval(7 * 86400))
        _ = apply([longer], at: late, to: &ledger)
        #expect(card(ledger, at: late).items.map(\.detail) == ["Runs until Jan 11, 13:00."])
        _ = apply([longer], at: longer.endsAt.addingTimeInterval(-hour), to: &ledger)
        #expect(card(ledger, at: longer.endsAt.addingTimeInterval(-hour)).items.first?.detail
            == "Ends Jan 11, 13:00.")
    }

    @Test("an offer taken back takes its notice along; another account's stays")
    func withdrawn() {
        var ledger = NoticeLedger()
        let other = Promotion(label: "50% more", startsAt: offer.startsAt, endsAt: offer.endsAt)
        _ = apply([offer], at: now, to: &ledger)
        _ = apply([other], at: now, to: &ledger, profile: "ab12cd34")
        #expect(card(ledger, at: now, labels: ["default": "a@example.com", "ab12cd34": "b@example.com"])
            .items.compactMap(\.detail).sorted() == [
                "a@example.com · Runs until Jan 4, 13:00.", "b@example.com · Runs until Jan 4, 13:00.",
            ])
        _ = apply([], at: now, to: &ledger)
        #expect(ledger.pending.map(\.profileID) == ["ab12cd34"])
    }

    @Test("a click opens the provider's own usage page")
    func click() {
        var ledger = NoticeLedger()
        _ = apply([offer], at: now, to: &ledger)
        let item = card(ledger, at: now).items[0]
        #expect(ClaudeProvider().noticeDestination(for: item) == .web(ClaudeProvider().links.usageSettings!))
        #expect(CodexProvider().noticeDestination(for: item) == CodexProvider().links.usageSettings.map { .web($0) })
    }
}
