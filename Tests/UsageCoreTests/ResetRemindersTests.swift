import Foundation
import Testing

@testable import UsageCore

/// When a saved reset is said to end soon, and every sentence about one.
/// Invented dates; the night is 22 to 8.
@Suite("Saved resets: times and words")
struct ResetRemindersTests {
    private typealias World = ResetWorld

    private func times(
        seen: String, end: String, told: Bool = true, in calendar: Calendar = World.calendar
    ) -> [String] {
        ResetReminders.times(
            seenAt: World.at(seen, in: calendar), wasTold: told, endsAt: World.at(end, in: calendar),
            calendar: calendar).map { "\($0.step) \(World.stamp($0.at, in: calendar))" }
    }

    @Test("three days, one day and three hours before the end")
    func steps() {
        #expect(times(seen: "2026-12-28 10:00", end: "2027-01-10 14:15")
            == ["72 Jan 7 14:15", "24 Jan 9 14:15", "3 Jan 10 11:15"])
    }

    @Test("never at night: the evening before instead")
    func nights() {
        #expect(times(seen: "2026-12-28 10:00", end: "2027-01-10 02:00")
            == ["72 Jan 6 21:00", "24 Jan 8 21:00", "3 Jan 9 21:00"])
        // That evening is over: its own time, night or not.
        #expect(times(seen: "2027-01-09 22:30", end: "2027-01-10 04:00") == ["3 Jan 10 01:00"])
    }

    @Test("what was just told isn't repeated, except by the last one")
    func soonAfterTelling() {
        #expect(times(seen: "2027-01-09 06:00", end: "2027-01-10 14:15") == ["3 Jan 10 11:15"])
        // Nobody was told (it can't be used yet): then the one-day one comes.
        #expect(times(seen: "2027-01-09 06:00", end: "2027-01-10 14:15", told: false)
            == ["24 Jan 9 14:15", "3 Jan 10 11:15"])
        #expect(times(seen: "2027-01-10 11:20", end: "2027-01-10 14:15").isEmpty)
    }

    @Test("the clocks change in between")
    func clockChange() {
        #expect(times(
            seen: "2027-03-20 10:00", end: "2027-04-05 10:30", in: World.calendar("Pacific/Auckland"))
            == ["72 Apr 2 11:30", "24 Apr 4 10:30", "3 Apr 4 21:00"])
    }

    @Test("at every minute of a day: in order, after the telling and before the end")
    func order() {
        let calendar = World.calendar("Pacific/Auckland")
        let seen = World.at("2027-03-20 10:00", in: calendar)
        for quarter in 0..<96 {
            let end = World.at("2027-04-04 00:00", in: calendar).addingTimeInterval(Double(quarter) * 900)
            let times = ResetReminders.times(seenAt: seen, wasTold: true, endsAt: end, calendar: calendar)
            #expect(times.map(\.step) == [72, 24, 3])
            #expect(zip(times, times.dropFirst()).allSatisfy { $0.at < $1.at })
            #expect(times.allSatisfy { $0.at > seen && $0.at < end })
            #expect(times.allSatisfy { (8..<22).contains(calendar.component(.hour, from: $0.at)) })
        }
    }

    // MARK: - Words

    private func texts(
        _ reset: SavedReset, seen: String = "2027-01-02 10:00", read: String? = nil
    ) -> (title: String, text: String, endTitle: String, endText: String) {
        let checked = World.at(seen), readAt = read.map { World.at($0) } ?? checked
        let held = World.held([reset], at: checked)[0]
        let moment = { (date: Date) in ResetWords.moment(date, calendar: World.calendar, locale: World.locale) }
        return (
            ResetWords.available(held),
            ResetWords.availableText(held, readAt: readAt, checkedAt: checked, moment: moment),
            ResetWords.ending(held),
            ResetWords.endingText(
                held, endsAt: reset.endsAt ?? readAt, readAt: readAt, checkedAt: checked, moment: moment))
    }

    @Test("every kind, one and several, in the provider's own words")
    func kinds() {
        #expect(texts(World.weekly()) == (
            "Weekly reset available", "Use it until Sunday, Jan 10 at 14:15. It clears your weekly limit.",
            "Weekly reset ends soon", "It's gone after Sunday, Jan 10 at 14:15. It clears your weekly limit."))
        #expect(texts(World.fable(2)) == (
            "2 Fable resets available",
            "Use them until Sunday, Feb 14 at 14:15. Each refills your Fable limit, not your whole week.",
            "2 Fable resets end soon",
            "They're gone after Sunday, Feb 14 at 14:15. Each refills your Fable limit, not your whole week."))
        let session = texts(SavedReset(
            kind: .session, count: 1, endsAt: World.weeklyEnd, availability: .whenLimitFull))
        #expect(session.title == "Session reset available" && session.text
            == "Use it until Sunday, Jan 10 at 14:15. It clears your 5-hour limit. You can use it once that limit is full.")
        #expect(texts(SavedReset(
            kind: .session, count: 2, endsAt: World.weeklyEnd, availability: .whenLimitFull)).endText
            == "They're gone after Sunday, Jan 10 at 14:15. Each clears your 5-hour limit. You can use one once that limit is full.")
        let unknown = { (availability: SavedReset.Availability) in
            texts(SavedReset(kind: .unknown, count: 1, endsAt: World.weeklyEnd, availability: availability))
        }
        #expect(unknown(.now).title == "Reset available")
        #expect(unknown(.now).text == "Use it until Sunday, Jan 10 at 14:15.")
        #expect(unknown(.whenLimitFull).text
            == "Use it until Sunday, Jan 10 at 14:15. It can be used once the limit is full.")
        #expect(texts(World.weekly(end: nil)).text == "When it ends isn't known, so no reminder comes. It clears your weekly limit.")
        #expect(texts(World.weekly(2, end: nil)).text
            == "When they end isn't known, so no reminder comes. Each clears your weekly limit.")
    }

    @Test("an answer over a day old says when it is from, and never that a reset was used")
    func oldAnswers() {
        #expect(texts(World.weekly(), seen: "2027-01-07 09:10", read: "2027-01-09 14:15").endText
            == "It's gone after Sunday, Jan 10 at 14:15. Last checked on Thursday, Jan 7 at 09:10, so you may have used it already.")
        #expect(texts(World.weekly(2), seen: "2027-01-07 09:10", read: "2027-01-09 14:15").endText
            == "They're gone after Sunday, Jan 10 at 14:15. Last checked on Thursday, Jan 7 at 09:10, so you may have used one already.")
        #expect(texts(World.heldBack, seen: "2027-01-07 09:10", read: "2027-01-09 14:15").endText
            == "It's gone after Sunday, Jan 10 at 14:15. It couldn't be used when last checked, on Thursday, Jan 7 at 09:10.")
        // A day old exactly still counts as fresh.
        #expect(texts(World.weekly(), seen: "2027-01-08 14:15", read: "2027-01-09 14:15").endText
            == "It's gone after Sunday, Jan 10 at 14:15. It clears your weekly limit.")
    }

    @Test("held back or not started: it ends all the same, and says what can't be done")
    func blocked() {
        #expect(texts(World.heldBack).endText
            == "It's gone after Sunday, Jan 10 at 14:15. It can't be used right now.")
        let starts = World.at("2027-01-09 18:00")
        #expect(texts(World.weekly(startsAt: starts), read: "2027-01-07 14:15").endText
            == "It's gone after Sunday, Jan 10 at 14:15. It can't be used before Saturday, Jan 9 at 18:00.")
        #expect(texts(World.weekly(startsAt: starts), seen: "2027-01-09 17:00", read: "2027-01-10 11:15").endText
            == "It's gone after Sunday, Jan 10 at 14:15. It clears your weekly limit.")
    }

    // MARK: - What the settings promise

    private func lines(_ watches: [ResetWatch], isSending: Bool = true) -> [String] {
        AlertsPhrasing.lines(for: watches, announcer: "Anthropic", app: "Agent Usage", isSending: isSending)
            .map(\.text)
    }

    private let promise = "you hear of each new reset, and again 3 days, 1 day and 3 hours before it ends. A reminder due at night comes the evening before. Once Agent Usage has told you of a reset, its reminders come even while the app is closed."

    @Test("no line promises a reminder without all three yeses")
    func promises() {
        #expect(lines([.init(name: "Client work", state: .on)]) == [
            "You hear of each new reset, and again 3 days, 1 day and 3 hours before it ends. A reminder due at night comes the evening before. Once Agent Usage has told you of a reset, its reminders come even while the app is closed.",
        ])
        #expect(lines([.init(name: "Client work", state: .on)], isSending: false)
            == ["With alerts on and allowed by macOS, \(promise)"])
        #expect(lines([.init(name: "Personal", state: .off)])
            == ["Only resets Anthropic announces. No reminder comes before a saved reset ends."])
        // Hidden or not metered, announced ones aren't told either.
        #expect(lines([]) == ["No Anthropic account is shown right now, so nothing is told."])
    }

    @Test("a list that can't be read: neither a promise nor \"no reminder\"")
    func unread() {
        for isSending in [true, false] {
            #expect(lines([.init(name: "work", state: .unread)], isSending: isSending)
                == ["Saved resets can't be checked, so you may not hear of a new one."])
        }
        #expect(lines([
            .init(name: "personal", state: .off), .init(name: "work", state: .unread), .init(name: "Client work", state: .on),
        ]) == [
            "Client work: \(promise)",
            "work: saved resets can't be checked, so you may not hear of a new one.",
            "personal: only resets Anthropic announces. No reminder comes before a saved reset ends.",
        ])
    }

    @Test("no list for the account is an answer: said as the panel says it, and no fault")
    func unlisted() {
        let watch = { (name: String?) in ResetWatch(name: name, state: .unlisted) }
        #expect(lines([watch(nil)]) == [
            "Anthropic gives no list for this account, so you hear of a new reset only when it's announced.",
        ])
        #expect(lines([watch("work"), watch("personal"), .init(name: "Client work", state: .on)]).last
            == "work and personal: Anthropic gives no list for these accounts,"
            + " so you hear of a new reset only when it's announced.")
        #expect(ClaudeProvider().savedResets!.words.reason(.notListed).sentence
            == "Anthropic gives no list for this account.")
    }

    @Test("a nickname stays as it was written; only our own words begin with a capital")
    func nicknames() {
        #expect(lines([
            .init(name: "iPad", state: .on), .init(name: "work", state: .off), .init(name: nil, state: .off),
        ]) == [
            "iPad: \(promise)",
            "work and the account without a nickname: only resets Anthropic announces. No reminder comes before a saved reset ends.",
        ])
        #expect(lines([.init(name: nil, state: .on), .init(name: nil, state: .off), .init(name: nil, state: .off)]) == [
            "The account without a nickname: \(promise)",
            "2 accounts without a nickname: only resets Anthropic announces. No reminder comes before a saved reset ends.",
        ])
    }

    @Test("the switch alone doesn't count: somebody must be able to read the list")
    func watchState() {
        let now = World.at("2027-01-07 10:00")
        func state(_ list: SavedResetsStatus?, isOn: Bool = true) -> ResetWatch.State {
            ResetWatch(name: nil, isOn: isOn, list: list, now: now).state
        }
        let known = World.status([World.weekly()], checkedAt: now, now: now)
        #expect(state(known) == .on && state(known, isOn: false) == .off)
        #expect(state(SavedResetsStatus(state: .waiting)) == .on)
        // `off` with the person's switch on: somebody else is signed in.
        #expect(state(SavedResetsStatus(state: .off)) == .unread && state(nil) == .unread)
        let old = now.addingTimeInterval(-2 * 86400)
        #expect(state(World.status([World.weekly()], checkedAt: old, failingSince: old, now: now)) == .unread)
        #expect(state(nil, isOn: false) == .off)
        let noList = World.status([], checkedAt: nil, failingSince: old, failure: .notListed, now: now)
        #expect(state(noList) == .unlisted)
        // Nobody was shown the notice, whatever an earlier sign-in here has.
        let unshown = SavedResetsStatus(state: .off, offBecause: .notShown)
        #expect(state(unshown, isOn: false) == .unshown && state(unshown) == .unshown)
        // Off for whoever is signed in, and on for somebody before them.
        let off = SavedResetsStatus(state: .off, offBecause: .turnedOff)
        #expect(state(off, isOn: false) == .off && state(off) == .off)
        #expect(lines([ResetWatch(name: nil, isOn: true, list: off, now: now)]) == [
            "Only announced resets: saved resets are off for whoever is signed in now."
                + " Reminders already set for an earlier sign-in still come.",
        ])
    }

    @Test("before the notice was seen the card promises only what is announced")
    func beforeTheNotice() {
        #expect(lines([.init(name: nil, state: .unshown)]) == [
            "Only resets Anthropic announces, until you have seen the notice about saved resets in the panel. No reminder comes before a saved reset ends.",
        ])
        #expect(lines([.init(name: "work", state: .unshown), .init(name: "Client work", state: .on)]).last
            == "work: only resets Anthropic announces, until you have seen the notice about saved resets in the panel. No reminder comes before a saved reset ends.")
    }

    @Test("beside the account's switch stands what a reminder still needs")
    func missing() {
        func missing(
            _ isOn: Bool, _ alertsOn: Bool, _ permission: AlertPermission, isShown: Bool = true
        ) -> String? {
            AlertsPhrasing.missing(
                forRemindersWith: isOn, alertsOn: alertsOn, permission: permission, isShown: isShown,
                app: "Agent Usage")
        }
        #expect(missing(true, false, .allowed)
            == "To be reminded before one ends, turn on “Send alerts” in General.")
        #expect(missing(false, false, .unknown) == "A reminder also needs “Send alerts” in General.")
        for answer in [AlertPermission.refused, .notAsked] {
            #expect(missing(true, true, answer) == "macOS doesn't let Agent Usage remind you yet. See Alerts in General.")
            #expect(missing(false, true, answer) == "A reminder also needs macOS's permission. See Alerts in General.")
        }
        #expect(missing(true, true, .allowed) == nil && missing(false, true, .allowed) == nil)
        for isOn in [true, false] {
            #expect(missing(isOn, true, .allowed, isShown: false)
                == "No alert or reminder comes while this agent is hidden. See Harnesses in General.")
        }
    }
}
