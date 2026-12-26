import Foundation
import Testing

@testable import UsageCore

/// The alert that leads to the notice about saved resets: once per sign-in,
/// never at night, gone with the notice, and never a stand-in for it. Invented
/// accounts.
@MainActor
@Suite("Alerts: the notice about saved resets")
struct UnshownNoticeAlertsTests {
    private typealias Bench = ResetAlertTests.Bench
    private let morning = ResetWorld.at("2027-01-10 10:00")

    private func account(
        _ key: String, _ owner: String?, name: String? = nil, provider: String = "claude", knowsNotices: Bool = true
    ) -> AlertAccount {
        AlertAccount(
            key: key, providerID: provider, agentName: "Claude Code", serviceName: "Claude", name: name,
            announced: knowsNotices ? [] : nil,
            saved: SavedResetsStatus(state: .off, offBecause: owner == nil ? .turnedOff : .notShown),
            unshown: owner.map { UnshownNotice(owner: $0, name: name, words: ResetWorld.words) })
    }

    @Test("what it says, and that a click leads to the account, not to the usage page")
    func words() async {
        let bench = Bench()
        defer { bench.close() }
        await bench.desk.look(at: [account("claude/a", "a", name: "Client work")], now: morning)
        #expect(bench.macOS.shown == [Alert(
            id: "reset|claude/a|unshown|a", title: "Saved resets are on. That has a risk.",
            subtitle: "Claude Code · Client work",
            body: "Anthropic doesn't allow how this works and could limit or close the account."
                + " Nothing is asked until you have seen the notice. Click to read it.",
            providerID: "claude", account: "claude/a")])
    }

    @Test("several at the same time: one alert that names them; it stays until the last was shown")
    func several() async {
        let bench = Bench()
        defer { bench.close() }
        let both = [account("a", "a", name: "Client work"), account("b", "b", name: "personal")]
        await bench.desk.look(at: both, now: morning)
        #expect(bench.macOS.shown.map(\.subtitle) == ["Claude Code · Client work and personal"])
        await bench.desk.look(at: [account("a", nil), both[1]], now: morning + 60)
        #expect(bench.macOS.standing.count == 1)
        // Not knowing for a while takes nothing back.
        await bench.desk.look(at: [account("a", nil, knowsNotices: false)], now: morning + 90)
        #expect(bench.macOS.standing.count == 1)
        await bench.desk.look(at: [account("a", nil), account("b", nil)], now: morning + 120)
        #expect(bench.macOS.standing.isEmpty && bench.macOS.shown.count == 1)
    }

    @Test("once per sign-in, also when cleared away, after a restart, and in another folder")
    func once() async {
        let bench = Bench()
        defer { bench.close() }
        await bench.desk.look(at: [account("a", "a")], now: morning)
        bench.macOS.standing = []
        await bench.desk.look(at: [account("a", "a")], now: morning + 60)
        bench.restart()
        await bench.desk.look(at: [account("b", "a")], now: morning + 86400)
        #expect(bench.macOS.shown.count == 1)
        // Somebody else signs in.
        await bench.desk.look(at: [account("a", "c")], now: morning + 86500)
        #expect(bench.macOS.shown.map(\.id) == ["reset|a|unshown|a", "reset|a|unshown|c"])
    }

    @Test("alerts off, refused or failing: nothing, and it isn't lost")
    func notSent() async {
        let bench = Bench(isOn: false)
        defer { bench.close() }
        let one = [account("a", "a")]
        await bench.desk.look(at: one, now: morning)
        #expect(bench.macOS.shown.isEmpty && bench.macOS.read == 0)
        bench.macOS.answer = .refused
        await bench.desk.setOn(true, now: morning + 60)
        #expect(bench.macOS.shown.isEmpty)
        bench.macOS.answer = .allowed
        bench.macOS.fails = true
        await bench.desk.look(at: one, now: morning + 120)
        #expect(bench.macOS.shown.isEmpty)
        bench.macOS.fails = false
        await bench.desk.look(at: one, now: morning + 180)
        #expect(bench.macOS.shown.count == 1)
    }

    @Test("not at night, in the zone the person is in")
    func night() {
        let auckland = ResetWorld.calendar("Pacific/Auckland")
        func isSent(_ time: String) -> Bool {
            !UnshownNoticeAlerts.news(
                for: [account("a", "a")], told: [], now: ResetWorld.at("2027-01-10 \(time)", in: auckland),
                calendar: auckland, locale: ResetWorld.locale).isEmpty
        }
        #expect(!isSent("07:59") && isSent("08:00") && isSent("21:59") && !isSent("22:00") && !isSent("00:30"))
    }

    @Test("the digest's card: only an unread one, and only of its account")
    func fromTheCard() {
        func card(seen: Bool) -> NoticesCard {
            NoticePhrasing.card(
                pending: [Notice(
                    id: "savedResetsOn|a", kind: Notice.Kind.savedResetsOn.rawValue, occurredAt: morning,
                    seenAt: seen ? morning : nil, recordedAt: morning, profileID: "default", owner: "a")],
                serviceName: "Claude", now: morning)
        }
        let words = ResetWorld.words
        #expect(card(seen: false).unshown(of: "default", words: words) == UnshownNotice(owner: "a", name: nil, words: words))
        #expect(card(seen: true).unshown(of: "default", words: words) == nil)
        #expect(card(seen: false).unshown(of: "other", words: words) == nil)
    }

    @Test("a memory from before this: read, and nothing in it is told again")
    func olderMemory() throws {
        let old = #"{"announcements":[]}"#
        #expect(try JSONDecoder().decode(AlertMemory.self, from: Data(old.utf8)) == AlertMemory())
    }
}
