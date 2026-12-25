import Foundation
import Testing

@testable import UsageCore

/// An account's saved resets in the panel, and what makes an announcement
/// quiet. Invented dates and accounts.
@Suite("Saved resets: notices")
@MainActor
struct SavedResetNoticeTests {
    private typealias World = ResetWorld

    private func apply(
        _ resets: [SavedReset], at text: String, checkedAt: String? = nil, owner: String? = "owner-a",
        profile: String = "default", to ledger: inout NoticeLedger
    ) -> Bool {
        let now = World.at(text)
        return NoticeDetector.apply(
            savedResets: World.status(resets, checkedAt: checkedAt.map { World.at($0) } ?? now, owner: owner, now: now),
            now: now, into: &ledger, profileID: profile, calendar: World.calendar)
    }

    private func cards(
        _ ledger: NoticeLedger, names: [String: String] = [:], at now: String = "2027-01-07 15:00"
    ) -> [NoticeCard] {
        NoticePhrasing.card(
            pending: ledger.pending, serviceName: "Claude",
            accountLabels: ["default": "me@example.com"], privateNames: names,
            now: World.at(now), calendar: World.calendar, locale: World.locale).items
    }

    @Test("one row for each reset: available, then three times that it ends")
    func wholeLife() {
        var ledger = NoticeLedger()
        #expect(apply([World.weekly()], at: "2026-12-28 10:00", to: &ledger))
        #expect(!apply([World.weekly()], at: "2026-12-29 10:00", to: &ledger))
        #expect(cards(ledger).map(\.title) == ["Weekly reset available · Claude"])
        #expect(cards(ledger, at: "2026-12-29 10:00").map(\.detail)
            == ["Use it until Jan 10, 14:15. It clears your weekly limit."])
        for (time, step) in [("07 14:15", 72), ("09 14:15", 24), ("10 11:15", 3)] {
            #expect(apply([World.weekly()], at: "2027-01-\(time)", to: &ledger))
            #expect(!apply([World.weekly()], at: "2027-01-\(time)", to: &ledger))
            #expect(cards(ledger).map(\.title) == ["Weekly reset ends soon · Claude"])
            #expect(ledger.pending.map(\.savedReset?.step) == [step])
            // Dismissed, it comes back with the next one.
            ledger.dismiss(id: ledger.pending[0].id, at: World.at("2027-01-\(time)"))
            #expect(!apply([World.weekly()], at: "2027-01-\(time)", to: &ledger) && ledger.pending.isEmpty)
        }
        #expect(apply([], at: "2027-01-10 13:00", to: &ledger))
        #expect(ledger.notices.isEmpty)
    }

    @Test("the account is its nickname or nothing, never the email")
    func names() {
        var ledger = NoticeLedger()
        _ = apply([World.weekly()], at: "2027-01-07 14:20", to: &ledger)
        #expect(cards(ledger).allSatisfy { $0.detail?.contains("@") == false })
        #expect(cards(ledger, names: ["default": "Client work"]).map(\.detail)
            == ["Client work · Use it until Jan 10, 14:15. It clears your weekly limit."])
    }

    @Test("dismissed stays dismissed, a month long and without an end; one more is told")
    func dismissed() {
        for end in [World.fableEnd, nil] {
            var ledger = NoticeLedger()
            _ = apply([World.fable(end: end)], at: "2026-12-28 10:00", to: &ledger)
            ledger.dismissAll(at: World.at("2026-12-28 11:00"))
            #expect(!apply([World.fable(end: end)], at: "2027-02-10 10:00", to: &ledger))
            #expect(ledger.pending.isEmpty)
            #expect(apply([World.fable(2, end: end)], at: "2027-02-10 11:00", to: &ledger))
            #expect(cards(ledger).map(\.title) == ["2 Fable resets available · Claude"])
            // One used: the row follows, silently.
            #expect(apply([World.fable(end: end)], at: "2027-02-10 12:00", to: &ledger))
            #expect(cards(ledger).map(\.title) == ["Fable reset available · Claude"])
        }
    }

    @Test("the second of two has its own row when its turn comes, though the first was waved away")
    func secondOfTwo() {
        let second = World.weekly(startsAt: World.at("2027-01-05 10:00"))
        var ledger = NoticeLedger()
        _ = apply([World.weekly(), second], at: "2026-12-28 10:00", to: &ledger)
        ledger.dismissAll(at: World.at("2026-12-28 11:00"))
        _ = apply([second], at: "2026-12-30 10:00", to: &ledger)
        #expect(ledger.pending.isEmpty)
        #expect(apply([second], at: "2027-01-05 10:05", to: &ledger))
        #expect(cards(ledger).map(\.title) == ["Weekly reset available · Claude"])
    }

    @Test("an answer over a day old: the row says when it is from, like the alert")
    func oldAnswer() {
        var ledger = NoticeLedger()
        _ = apply([World.weekly()], at: "2027-01-05 09:10", to: &ledger)
        #expect(cards(ledger).map(\.detail) == [
            "Use it until Jan 10, 14:15. Last checked on Jan 5, 09:10, so you may have used it already.",
        ])
        // Checked again, with nothing new to tell.
        #expect(!apply([World.weekly()], at: "2027-01-07 09:10", to: &ledger))
        #expect(cards(ledger).map(\.detail) == ["Use it until Jan 10, 14:15. It clears your weekly limit."])
    }

    @Test("held back: no row before it ends soon; a pause hides it and brings it back")
    func heldBack() {
        var ledger = NoticeLedger()
        #expect(!apply([World.heldBack], at: "2026-12-28 10:00", to: &ledger))
        _ = apply([World.weekly()], at: "2026-12-28 11:00", to: &ledger)
        #expect(ledger.pending.count == 1)
        _ = apply([World.heldBack], at: "2026-12-28 12:00", to: &ledger)
        #expect(ledger.pending.isEmpty)
        _ = apply([World.weekly()], at: "2026-12-28 13:00", to: &ledger)
        #expect(ledger.pending.count == 1 && ledger.notices.count == 1)

        var blocked = NoticeLedger()
        _ = apply([World.heldBack], at: "2027-01-07 14:20", to: &blocked)
        #expect(cards(blocked).map(\.detail) == ["It's gone after Jan 10, 14:15. It can't be used right now."])
    }

    @Test("no clear answer, or somebody else signed in, takes no row away; another owner's list does")
    func whatCancels() {
        var ledger = NoticeLedger()
        _ = apply([World.weekly()], at: "2026-12-28 10:00", to: &ledger)
        _ = apply([World.weekly()], at: "2026-12-28 10:00", profile: "ab12cd34", to: &ledger)
        let before = ledger.notices
        #expect(!apply([], at: "2026-12-28 12:00", owner: nil, to: &ledger))
        for status in [nil, SavedResetsStatus(state: .waiting, owner: "owner-a")] {
            #expect(!NoticeDetector.apply(savedResets: status, now: World.at("2026-12-28 12:00"), into: &ledger))
        }
        #expect(ledger.notices == before)
        // The clock alone moves an old answer on.
        #expect(apply([World.weekly()], at: "2027-01-07 14:20", checkedAt: "2026-12-28 10:00", to: &ledger))
        #expect(apply([], at: "2027-01-07 14:21", owner: "owner-b", to: &ledger))
        #expect(ledger.notices.map(\.profileIDOrDefault) == ["ab12cd34"])
        #expect(NoticeDetector.forgetSavedResets(in: &ledger) { id, _ in id != "default" })
        #expect(ledger.notices.isEmpty)
    }

    @Test("a row survives the file, and a kind this build doesn't know never crashes a face")
    func file() throws {
        var ledger = NoticeLedger()
        _ = apply([World.weekly()], at: "2026-12-28 10:00", to: &ledger)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        #expect(try decoder.decode([Notice].self, from: encoder.encode(ledger.notices)) == ledger.notices)
        let provider = ClaudeProvider()
        for card in cards(ledger) {
            #expect(provider.noticeDestination(for: card) != nil)
        }
        #expect(cards(ledger).allSatisfy { $0.quiet == nil && $0.dismissable })
    }

    // MARK: - What the list brought, and when

    @Test("the list remembers when it last brought something new")
    func newAt() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "resets-new-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = SavedResetsLedger(directory: folder)
        let start = World.at("2026-12-28 10:00")
        func land(_ resets: [SavedReset], _ hours: Double) -> Double? {
            ledger.land(.known(resets), for: "owner-a", at: start + hours * 3600)
            return ledger.answers["owner-a"]?.newAt.map { $0.timeIntervalSince(start) / 3600 }
        }
        #expect(land([], 0) == nil)
        #expect(land([World.weekly(2)], 1) == 1)
        #expect(land([World.weekly(1)], 2) == 1, "one was used")
        #expect(land([World.weekly(1, end: World.weeklyEnd + 0.5)], 3) == 1, "a stamp that wobbles")
        #expect(land([World.weekly(1), World.fable()], 4) == 4)
        #expect(land([World.weekly(1), SavedReset(kind: .unknown, count: 1, endsAt: World.fableEnd)], 5) == 4)
        #expect(land([], 6) == 4)
        ledger.land(.failed(.refused), for: "owner-a", at: start + 7 * 3600)
        #expect(ledger.answers["owner-a"]?.newAt == start + 4 * 3600)
        #expect(land([World.weekly(1)], 8) == 8)
    }

    @Test("of the resets of one end, an unnamed one only takes the one without a better match")
    func matching() {
        let now = World.at("2026-12-28 10:00")
        let old = World.held([World.weekly(end: World.fableEnd), World.fable()], at: now)
        let new = World.held([
            SavedReset(kind: .unknown, count: 1, endsAt: World.fableEnd), World.weekly(end: World.fableEnd),
            World.weekly(end: World.weeklyEnd),
        ], at: now)
        #expect(ResetMatch.pair(new, with: old) == [1, 0, nil])
    }
}
