import CoreGraphics
import Foundation
import Testing

@testable import UsageCore

/// What counts as shown in a window, and how a face groups the notice.
@Suite("Saved resets: what a face shows")
struct SavedResetsNoticeTests {
    private let start = DigestQueryTests.iso("2027-01-10T08:00:00Z")
    private let still = CGPoint(x: 10, y: 10)

    /// Looks every half second; whether it counted at any of them.
    private func looks(
        _ showing: inout NoticeShowing, from: TimeInterval = 0, for seconds: TimeInterval,
        isWhole: Bool = true, moving: Bool = false
    ) -> Bool {
        var hasShown = false
        let last = Int(seconds / NoticeShowing.step)
        for tick in 0...last {
            let after = from + Double(tick) * NoticeShowing.step
            // It comes back to where it was, or the next look would see it move.
            let pointer = moving && tick < last ? CGPoint(x: after, y: 0) : still
            hasShown = showing.look(isWhole: isWhole, pointer: pointer, at: start + after) || hasShown
        }
        return hasShown
    }

    @Test("opened by a click: two seconds whole, not a moment sooner")
    func twoSeconds() {
        var showing = NoticeShowing()
        showing.noteHand(at: start)
        #expect(!looks(&showing, for: 1.5))
        #expect(looks(&showing, from: 2, for: 0))
    }

    @Test("cut off, covered or closed for a moment: from the start again")
    func broken() {
        var showing = NoticeShowing()
        showing.noteHand(at: start)
        #expect(!looks(&showing, for: 1.5) && !looks(&showing, from: 2, for: 0, isWhole: false))
        #expect(!looks(&showing, from: 2.5, for: 1.5) && looks(&showing, from: 4.5, for: 0))
    }

    @Test("open on an empty desk: never; a hand on the mouse and it counts; a minute later no more")
    func emptyDesk() {
        var showing = NoticeShowing()
        #expect(!looks(&showing, for: 600))
        #expect(looks(&showing, from: 600.5, for: 1, moving: true))
        #expect(!looks(&showing, from: 663, for: 60))
    }

    @Test("the Mac slept in between, or its clock was set back: from the start again")
    func gaps() {
        for gap in [3600.0, -30] {
            var showing = NoticeShowing()
            showing.noteHand(at: start)
            #expect(!looks(&showing, for: 1.5))
            showing.noteHand(at: start + gap)
            #expect(!looks(&showing, from: gap, for: 1.5) && looks(&showing, from: gap + 2, for: 0))
        }
    }

    @Test("whole means every edge, and something must be there at all")
    func whole() {
        let visible = CGRect(x: 0, y: 100, width: 332, height: 400)
        let isWhole = { NoticeShowing.isWhole($0, in: visible) }
        #expect(isWhole(CGRect(x: 0, y: 100, width: 332, height: 150)))
        #expect(!isWhole(CGRect(x: 0, y: 98, width: 332, height: 150)))
        #expect(!isWhole(CGRect(x: 0, y: 360, width: 332, height: 150)))
        #expect(!isWhole(CGRect(x: 0, y: 100, width: 332, height: 500)) && !isWhole(.zero))
        #expect(!NoticeShowing.isWhole(.zero, in: .zero))
    }

    // MARK: - One text, several accounts

    private func card(_ owner: String, name: String?, seen: Bool, minute: Double, text: String = "Text") -> NoticeCard {
        NoticeCard(
            id: "savedResetsOn|\(owner)", kind: "savedResetsOn", severity: nil, title: "On", detail: text,
            when: "08:00", occurredAt: start + minute * 60, endedAt: nil, ongoing: false, dismissable: seen, seen: seen,
            ownsMenuBarSurface: false, url: nil, components: [], profile: owner, owner: owner, account: name)
    }

    @Test("the text once, the accounts in the order they came, and which still have to be shown")
    func grouped() throws {
        let other = NoticeCard(
            id: "reset|1", kind: "reset", severity: nil, title: "Limit reset", detail: nil, when: "08:00",
            occurredAt: start, endedAt: nil, ongoing: false, dismissable: true, seen: false,
            ownsMenuBarSurface: false, url: nil, components: [])
        let list = NoticesCard(indicator: true, pendingCount: 4, items: [
            card("b", name: "personal", seen: false, minute: 5), other,
            card("a", name: "Client work", seen: true, minute: 0),
            card("c", name: nil, seen: false, minute: 9, text: "Another provider's"),
        ])
        #expect(list.savedResetsNotices.map(\.text) == ["Text", "Another provider's"])
        let first = try #require(list.savedResetsNotices.first)
        #expect(first.accounts.map(\.name) == ["Client work", "personal"] && first.accounts.map(\.owner) == ["a", "b"])
        #expect(first.unshown == ["savedResetsOn|b"])
        #expect(list.otherItems.map(\.id) == ["reset|1"])
        #expect(NoticesCard(indicator: true, pendingCount: 1, items: [other]).savedResetsNotices.isEmpty)
    }
}
