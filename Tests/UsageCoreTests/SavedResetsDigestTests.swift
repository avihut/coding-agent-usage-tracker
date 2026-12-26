import Foundation
import Testing

@testable import UsageCore

/// What the digest, `usage-cli resets` and the notices say about saved
/// resets. Invented amounts; no kind stands out.
@Suite("Saved resets: digest")
struct SavedResetsDigestTests {
    private let now = DigestQueryTests.iso("2027-01-10T08:00:00Z")
    private let posix = Locale(identifier: "en_US_POSIX")
    private let day: TimeInterval = 86400
    private let words = ClaudeProvider().savedResets!.words

    private func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func reset(
        _ kind: SavedReset.Kind, _ count: Int = 1, model: String? = nil, in days: Double? = 20,
        _ availability: SavedReset.Availability = .now
    ) -> SavedReset {
        SavedReset(
            kind: kind, model: model, count: count, endsAt: days.map { now + $0 * day },
            availability: availability)
    }

    private func status(
        _ answer: SavedResetsLedger.Answer, times: SavedResetsLedger.Times? = nil, owner: String? = "mark",
        at when: Date? = nil, zone: String = "UTC"
    ) -> SavedResetsStatus {
        SavedResetsStatus(
            SavedResetsInput(words: words, owner: owner, answer: answer, times: times),
            now: when ?? now, calendar: calendar(zone), locale: posix)
    }

    private func known(_ resets: [SavedReset]) -> SavedResetsStatus {
        status(.init(resets: resets, checkedAt: now))
    }

    // MARK: - Words

    @Test("every kind says what it is, how many, until when and what it does")
    func captions() {
        let groups = known([
            reset(.weekly, 3), reset(.model, 1, model: "Fable"), reset(.session, 2), reset(.unknown, 4),
        ]).groups
        #expect(groups.map(\.caption) == [
            "3 saved weekly resets", "1 saved Fable reset", "2 saved session resets", "4 saved resets",
        ])
        #expect(groups.map(\.shortCaption) == ["3 weekly", "1 Fable", "2 session", "4 resets"])
        #expect(groups.map(\.detail) == [
            "Clears your weekly limit.", "Refills your Fable limit, not your whole week.",
            "Clears your 5-hour limit.", nil,
        ])
        #expect(Set(groups.map(\.endsCaption)) == ["until Jan 30, 08:00"])
        let undated = known([reset(.weekly, in: nil)]).groups.first
        #expect(undated?.endsAt == nil && undated?.endsCaption == nil)
    }

    @Test("the end is told in the reader's own time")
    func zones() {
        let end = { (zone: String) in
            status(.init(resets: [reset(.session)], checkedAt: now), zone: zone).groups.first?.endsCaption
        }
        #expect(end("Asia/Kolkata") == "until Jan 30, 13:30")
        #expect(end("Pacific/Auckland") == "until Jan 30, 21:00")
    }

    @Test("waiting for a full limit still counts; held back doesn't, and says so")
    func availability() {
        let groups = known([
            reset(.weekly, 1, .whenLimitFull), reset(.unknown, 1, .whenLimitFull),
            reset(.session, 1, .notNow), reset(.unknown, 1, .notNow),
        ]).groups
        #expect(groups.map(\.isAvailable) == [true, true, false, false])
        #expect(groups.map(\.detail) == [
            "Clears your weekly limit. Can be used once that limit is full.",
            "Can be used once the limit is full.",
            "Clears your 5-hour limit. Can't be used right now.", "Can't be used right now.",
        ])
    }

    // MARK: - States

    @Test("off, waiting, none and can't check are four different things")
    func states() {
        #expect(status(.init(), owner: nil) == SavedResetsStatus(state: .off, offBecause: .noSignIn))
        #expect(status(.init()) == SavedResetsStatus(state: .waiting, owner: "mark"))
        #expect(known([]).stateValue == .known && !known([]).isShown(at: now))
        // An old "none" nobody has checked since, and one in a digest nobody
        // rewrites; a reset that was there still is.
        #expect(status(.init(checkedAt: now - 2 * day)).stateValue == .waiting)
        #expect(status(.init(resets: [reset(.weekly)], checkedAt: now - 2 * day)).stateValue == .known)
        #expect(known([]).isKnown(at: now + 3600) && !known([]).isKnown(at: now + 2 * day))
        let failed = status(.init(failingSince: now - 3600, failure: .noVersion))
        #expect(failed.stateValue == .cantCheck && failed.isShown(at: now) && failed.checkedAt == nil)
        #expect(failed.problem?.caption == "can't check since 07:00")
        #expect(failed.problem?.detail == "Claude Code hasn't run in a terminal here for 7 days.")
        #expect(failed.problem?.lastKnown == nil && failed.problem?.nextTryAt == nil)
    }

    private func waiting(
        _ answer: SavedResetsLedger.Answer = .init(), asked: Date? = nil, next: Date? = nil
    ) -> SavedResetsStatus {
        SavedResetsStatus(
            SavedResetsInput(
                words: words, owner: "mark", answer: answer, askedSince: asked, nextCheckAt: next),
            now: now, calendar: calendar(), locale: posix)
    }

    @Test("a wait is never blank: it is being asked, or when it will be, or not yet")
    func waits() {
        let checking = waiting(asked: now - 10, next: now + 60)
        #expect(checking.waitLine(at: now) == "checking…" && checking.isShown(at: now))
        // Nobody rewrites the digest of an engine that died meanwhile.
        let again = now - 10 + TriggerGate.floor
        #expect(checking.nextCheckAt == again)
        #expect(checking.waitLine(at: again - 1) == "checking…" && checking.waitLine(at: again) == "not checked yet")
        // Nor does one that hangs claim it for good.
        #expect(waiting(asked: now - TriggerGate.floor, next: now + 3300).waitCaption == "next check 08:55")
        let next = waiting(next: now + 3300)
        #expect(next.waitLine(at: now) == "next check 08:55" && next.nextCheckAt == now + 3300)
        // A time that has passed is no promise, whoever reads it.
        #expect(next.waitLine(at: now + 3300) == "not checked yet")
        #expect(waiting(next: now - 1) == SavedResetsStatus(state: .waiting, owner: "mark"))
        // Another day, and a date once the day of the week would be ambiguous.
        #expect(waiting(next: now + 23 * 3600).waitCaption == "next check Mon 07:00")
        #expect(waiting(next: now + 8 * day).waitCaption == "next check Jan 18, 08:00")
        // A writer from before the words.
        let older = SavedResetsStatus(state: .waiting)
        #expect(older.waitLine(at: now) == "not checked yet" && older.isShown(at: now))
        // After days with the Mac off: in the digest from before, and in the
        // first new one.
        let friday = known([])
        #expect(friday.waitLine(at: now) == nil && !friday.isShown(at: now))
        #expect(friday.waitLine(at: now + 3 * day) == "not checked yet" && friday.isShown(at: now + 3 * day))
        #expect(waiting(.init(checkedAt: now - 3 * day), asked: now).waitLine(at: now) == "checking…")
        // Nothing else says it.
        #expect(known([reset(.weekly)]).waitLine(at: now) == nil)
        #expect(SavedResetsStatus(state: .off).waitLine(at: now) == nil)
        #expect(status(.init(failingSince: now, failure: .offline)).waitLine(at: now) == nil)
    }

    @Test("a failure is told once the last answer is a day old, with what was known")
    func patience() {
        let answer = SavedResetsLedger.Answer(
            resets: [reset(.session, 2)], checkedAt: now - 23 * 3600, failingSince: now - 22 * 3600,
            failure: .refused)
        let times = SavedResetsLedger.Times(askedAt: now - 22 * 3600, pausedUntil: now + 2 * 3600)
        let early = status(answer, times: times)
        #expect(early.stateValue == .known && early.problem == nil)
        #expect(early.asOfCaption == "as of Sat 09:00")
        let late = status(answer, times: times, at: now + 3600)
        #expect(late.stateValue == .cantCheck && late.asOfCaption == nil)
        #expect(late.problem?.caption == "can't check since Sat 10:00")
        #expect(late.problem?.detail == "Anthropic refused the request. Next try 10:00.")
        #expect(late.problem?.nextTryCaption == "next try 10:00")
        #expect(late.problem?.lastKnown == "Last known: 2 session resets, until Jan 30, 08:00.")
        #expect(late.groups.count == 1)
    }

    @Test("one that is over leaves an old answer, and one that starts joins it")
    func timePasses() {
        let answer = SavedResetsLedger.Answer(
            resets: [
                reset(.weekly, in: 0.01),
                SavedReset(kind: .session, count: 1, startsAt: now + 60, endsAt: now + 5 * day),
            ], checkedAt: now)
        let early = status(answer).groups
        #expect(early.map(\.kind) == ["weekly", "session"])
        #expect(early.map(\.isAvailable) == [true, false])
        #expect(early[1].startsAt == now + 60)
        #expect(early[1].detail == "Clears your 5-hour limit. Can't be used before Jan 10, 08:01.")
        let later = status(answer, at: now + 3600).groups
        #expect(later.map(\.kind) == ["session"] && later[0].isAvailable && later[0].startsAt == nil)
        // A digest nobody rewrote.
        #expect(status(answer).groups(at: now + 3600).map(\.kind) == ["session"])
        #expect(status(answer).groups(at: now + 6 * day).isEmpty)
        // All over, and nobody has looked since: that isn't "none".
        #expect(status(answer).waitLine(at: now + 6 * day) == "not checked yet")
        let brief = status(.init(resets: [reset(.weekly, in: 0.01)], checkedAt: now))
        #expect(!brief.isShown(at: now + 3600))
    }

    @Test("every cause has its sentence and its short form")
    func reasons() {
        for cause in [
            SavedResetsFailure.refused, .tooOld, .noVersion, .offline, .signInExpired, .unreadable,
            .notListed, .notSaved, .stillReading,
        ] {
            let problem = status(.init(failingSince: now, failure: cause)).problem
            #expect(problem?.cause == cause.rawValue)
            #expect(problem?.detail.hasSuffix(".") == true && problem?.shortReason.isEmpty == false)
        }
    }

    @Test("no list for this account: said as an answer, not as a fault")
    func notListed() throws {
        let none = SavedResetsStatus(
            SavedResetsInput(
                words: ClaudeProvider().savedResets!.words, owner: "o",
                answer: .init(failingSince: now, failure: .notListed),
                times: .init(askedAt: now, pausedUntil: now + day)),
            now: now, calendar: calendar(), locale: posix)
        let problem = try #require(none.problem)
        #expect(problem.isNoList && problem.caption == "no list")
        #expect(problem.detail.hasPrefix("Anthropic gives no list for this account. Next try "))
        #expect(try run(["resets"], none).stdout == "saved resets: \(problem.detail)")
        #expect(status(.init(failingSince: now, failure: .refused)).problem?.isNoList == false)
    }

    // MARK: - usage-cli

    private func run(_ args: [String], _ resets: SavedResetsStatus?, at when: Date? = nil) throws -> QueryOutput {
        let provider = ClaudeProvider()
        let base = LiveStateBuilder.build(
            provider: provider, host: "daemon", pid: 1, appVersion: "0", state: .loading, predictions: [:],
            samples: [], timeline: [], activity: [], pricing: provider.bundledRates,
            colorLedger: ModelColorLedger(), graceSeconds: 60, activeInterval: 300, paceMultiplier: 1,
            nextPollAt: nil, backoffUntil: nil, apiBudget: nil, now: now, calendar: calendar(), locale: posix)
        // Through the wire, as a real one arrives.
        var object = try #require(
            try JSONSerialization.jsonObject(with: LiveState.encoder().encode(base)) as? [String: Any])
        var engine = try #require(object["engine"] as? [String: Any])
        #expect(engine["savedResets"] == nil)
        if let resets {
            engine["savedResets"] = try JSONSerialization.jsonObject(with: LiveState.encoder().encode(resets))
        }
        object["engine"] = engine
        let digest = try LiveState.decoder().decode(
            LiveState.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(digest.engine.savedResets == resets)
        return DigestQuery.run(
            arguments: args, digest: digest, rawDigest: try LiveState.encoder().encode(digest),
            environment: [:], now: when ?? now)
    }

    @Test("resets: a line each, 0 only for a clear none, nothing when it isn't known")
    func query() throws {
        let some = known([reset(.weekly, 2), reset(.session, 3, .notNow), reset(.unknown, 1, in: nil)])
        #expect(try run(["resets"], some).stdout == """
            2 saved weekly resets · until Jan 30, 08:00
            3 saved session resets · until Jan 30, 08:00 · can't be used right now
            1 saved reset
            """)
        #expect(try run(["resets", "count"], some).stdout == "3")
        #expect(try run(["resets", "--raw", "--header"], some).stdout == """
            kind\tcount\tends_at\tavailability
            weekly\t2\t2027-01-30T08:00:00Z\tnow
            session\t3\t2027-01-30T08:00:00Z\tnotNow
            unknown\t1\t\tnow
            """)
        #expect(try run(["resets"], known([])).stdout == "no saved resets")
        #expect(try run(["resets", "count"], known([])).stdout == "0")

        let died = SavedResetsStatus(state: .known, checkedAt: now - 2 * day)
        #expect(try run(["resets", "count"], died).stdout == "")
        #expect(try run(["resets"], died).stdout == "saved resets: not checked yet")
        #expect(try run(["resets"], waiting(asked: now)).stdout == "saved resets: checking…")
        #expect(try run(["resets"], SavedResetsStatus(state: .off, offBecause: .notShown)).stdout
            == "saved resets not asked yet: read the notice first")
        #expect(try run(["resets"], SavedResetsStatus(state: .off, offBecause: .turnedOff)).stdout == "")
        #expect(try run(["resets"], waiting(next: now + 3300)).stdout == "saved resets: next check 08:55")

        let failed = status(
            .init(resets: [reset(.weekly, 2)], checkedAt: now - 3 * day, failingSince: now - 2 * day, failure: .refused))
        #expect(try run(["resets"], failed).stdout == """
            can't check saved resets since Fri 08:00: refused
            Last known: 2 weekly resets, until Jan 30, 08:00.
            """)
        for unknown in [failed, status(.init()), status(.init(), owner: nil), nil] {
            #expect(try run(["resets", "count"], unknown).stdout == "")
            #expect(try run(["resets", "count", "--json"], unknown).stdout == "null")
            #expect(try run(["resets", "--raw"], unknown).stdout == "")
        }
        #expect(try run(["resets"], nil).stdout == "" && run(["resets", "--json"], nil).stdout == "null")
        #expect(try run(["resets", "x"], some).exitCode == 19)
    }

    // MARK: - Beside an announcement

    private func announced(at when: Date) -> NoticeLedger {
        var ledger = NoticeLedger()
        NoticeDetector.apply(
            promotions: [Promotion(
                label: nil, startsAt: now - day, endsAt: now + 10 * day,
                words: VendorWords(headline: "A thank-you", text: "You get a limit reset.", source: "s"))],
            account: "u|o", now: when, into: &ledger)
        return ledger
    }

    private func card(_ ledger: NoticeLedger) throws -> NoticeCard {
        try #require(NoticePhrasing.card(
            pending: ledger.pending, serviceName: "Claude", accountLabels: [:], now: now,
            calendar: calendar(), locale: posix).items.first)
    }

    /// As the alerts read it off the digest.
    private func announcement(_ ledger: NoticeLedger) throws -> Announcement? {
        let card = NoticePhrasing.card(
            pending: ledger.pending, serviceName: "Claude", accountLabels: [:], now: now,
            calendar: calendar(), locale: posix)
        return card.announcements(to: try #require(card.items.first?.profile)).first
    }

    @Test("the account's own list says whether an announced reset is there")
    func verdicts() throws {
        var ledger = announced(at: now)
        #expect(try card(ledger).resetKey != nil && card(ledger).quiet == nil)

        // Switched on when it arrived: held back until the answer.
        #expect(NoticeDetector.compare(announcedWith: .init(), now: now, into: &ledger))
        #expect(try card(ledger).quiet == true && card(ledger).resetKey != nil)
        NoticeDetector.compare(announcedWith: .init(), now: now + 7100, into: &ledger)
        #expect(try card(ledger).quiet == true)
        // The lid closed on it: nobody has asked yet, and it may be used.
        NoticeDetector.compare(announcedWith: .init(), now: now + 0.5 * day, into: &ledger)
        #expect(try card(ledger).quiet == true)
        var unasked = ledger
        NoticeDetector.compare(announcedWith: .init(), now: now + day, into: &unasked)
        #expect(try card(unasked).quiet == nil)
        // The answer never came: told as with the switch off.
        NoticeDetector.compare(announcedWith: .init(), isStuck: true, now: now + 7200, into: &ledger)
        #expect(try card(ledger).quiet == nil && card(ledger).resetKey != nil)
        #expect(try card(ledger).note == "This app can't see whether you still have it.")
        // And not taken back for the next wait.
        NoticeDetector.compare(announcedWith: .init(), now: now + 7300, into: &ledger)
        #expect(try card(ledger).resetKey != nil)

        let checked = { (resets: [SavedReset], newAt: Date?) in
            SavedResetsLedger.Answer(resets: resets, checkedAt: now + 7400, newAt: newAt)
        }
        NoticeDetector.compare(announcedWith: checked([], nil), now: now + 7400, into: &ledger)
        // Quiet, not gone.
        #expect(try card(ledger).quiet == true && card(ledger).resetKey != nil)
        #expect(try card(ledger).note
            == "Claude's list for this account shows none: used, or never given.")
        // One it had long before the announcement is not the announced one.
        NoticeDetector.compare(
            announcedWith: checked([reset(.session)], now - 2 * day), now: now + 7400, into: &ledger)
        #expect(try ledger.pending.first?.listVerdict == "nothingNew" && card(ledger).quiet == true)
        #expect(try card(ledger).note
            == "Claude's list for this account shows no new one. Those you have are listed under the limits.")
        // The list tells it, so the announcement needn't.
        NoticeDetector.compare(
            announcedWith: checked([reset(.session)], now + 7400), now: now + 7400, into: &ledger)
        #expect(try card(ledger).quiet == true && card(ledger).resetKey != nil)
        #expect(try card(ledger).note == "Your saved resets are listed under the limits.")
        // One that hasn't started is there, so it isn't "never given".
        let soon = SavedReset(kind: .weekly, count: 1, startsAt: now + day, endsAt: now + 9 * day)
        #expect(!NoticeDetector.compare(
            announcedWith: checked([soon], now - 0.5 * day), now: now + 7400, into: &ledger))
        // Used since, or run out: still quiet, and it says so.
        NoticeDetector.compare(announcedWith: checked([], now), now: now + 7400, into: &ledger)
        #expect(try card(ledger).quiet == true)
        #expect(try card(ledger).note
            == "Claude's list for this account no longer shows one: used, or over.")
        // Switched off: back to not knowing, on a dismissed row too.
        var dismissed = ledger
        dismissed.dismissAll(at: now + 7400)
        NoticeDetector.compare(announcedWith: nil, now: now + 7400, into: &ledger)
        #expect(try card(ledger).note == "This app can't see whether you still have it.")
        NoticeDetector.compare(announcedWith: nil, now: now + 7400, into: &dismissed)
        #expect(dismissed.notices.allSatisfy { $0.listVerdict == nil })
    }

    @Test("none from before the announcement proves nothing, and neither does an old answer")
    func olderAnswers() throws {
        var ledger = announced(at: now)
        NoticeDetector.compare(announcedWith: .init(checkedAt: now - 60), now: now, into: &ledger)
        #expect(ledger.pending.first?.listVerdict == "asking")
        #expect(try announcement(ledger)?.isQuiet == true && announcement(ledger)?.isAsking == true)
        // Old, and nobody has asked since: it stands. Asked in vain: it falls.
        let old = SavedResetsLedger.Answer(checkedAt: now + 60)
        NoticeDetector.compare(announcedWith: old, now: now + 2 * day, into: &ledger)
        #expect(ledger.pending.first?.listVerdict == "notListed")
        #expect(try announcement(ledger)?.isQuiet == true && announcement(ledger)?.isAsking == false)
        // One refusal, a day's pause: still standing when it may ask again.
        NoticeDetector.compare(announcedWith: old, isStuck: true, now: now + 60 + 2 * day - 1, into: &ledger)
        #expect(ledger.pending.first?.listVerdict == "notListed")
        NoticeDetector.compare(announcedWith: old, isStuck: true, now: now + 60 + 2 * day, into: &ledger)
        #expect(ledger.pending.first?.listVerdict == nil)
        #expect(try card(ledger).resetKey != nil)
        // One that has told of a new reset stands for good, also in vain.
        let told = SavedResetsLedger.Answer(resets: [reset(.weekly)], checkedAt: now + 60, newAt: now + 60)
        NoticeDetector.compare(announcedWith: told, isStuck: true, now: now + 5 * day, into: &ledger)
        #expect(ledger.pending.first?.listVerdict == "listed")
    }

    @Test("held back for an answer, told after two hours without one", arguments: [
        SavedResetsFailure.notSaved, .stillReading,
    ])
    @MainActor func neverKept(failure: SavedResetsFailure) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "resets-kept-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let asked = SavedResetsLedger(directory: folder, now: now)
        var ledger = announced(at: now)
        let compare = { (later: TimeInterval) in
            asked.fail(failure, for: "mark", at: now + later)
            NoticeDetector.compare(
                announcedWith: asked.answers["mark"], isStuck: asked.isStuck("mark", at: now + later),
                now: now + later, into: &ledger)
            return ledger.pending.first?.listVerdict
        }
        #expect(compare(0) == "asking" && compare(3600) == "asking")
        #expect(compare(7200) == nil)
        #expect(try card(ledger).resetKey != nil && card(ledger).quiet == nil)
    }
}
