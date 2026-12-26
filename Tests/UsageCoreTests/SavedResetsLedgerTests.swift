import Foundation
import Testing

@testable import UsageCore

/// The hour between two requests, the day after a refusal, and the files that
/// keep both over a restart.
@MainActor
@Suite("Saved resets: ledger")
struct SavedResetsLedgerTests {
    private let now = DigestQueryTests.iso("2027-01-10T08:00:00Z")
    private let owner = SavedResetsLedger.owner(of: "u|o")
    private let two = [SavedReset(kind: .session, count: 2, endsAt: nil)]
    private let hour: TimeInterval = 3600

    private func withFolder(_ body: (URL) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appending(path: "resets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @Test("an hour between two requests, over a restart and a clock set back")
    func spacing() {
        withFolder { folder in
            let first = SavedResetsLedger(directory: folder, now: now)
            #expect(first.mayAsk(owner, from: nil, at: now))
            #expect(first.begin(owner, at: now))
            #expect(!first.mayAsk(owner, from: nil, at: now + hour - 1))
            #expect(first.mayAsk("somebody-else", from: nil, at: now))
            let second = SavedResetsLedger(directory: folder, now: now + 60)
            #expect(!second.mayAsk(owner, from: nil, at: now + hour - 1))
            #expect(second.mayAsk(owner, from: nil, at: now + hour))
            #expect(!second.mayAsk(owner, from: nil, at: now - 60))
            // The clock set back a month: an hour from then, no sooner, no later.
            let then = now - 30 * 86400
            #expect(!second.mayAsk(owner, from: nil, at: then))
            #expect(!second.mayAsk(owner, from: nil, at: then + hour - 1))
            #expect(second.mayAsk(owner, from: nil, at: then + hour))
        }
    }

    @Test("when it may be asked next: after the hour and a pause, reckoned with a clock set back")
    func soonest() {
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            #expect(ledger.soonest(owner, from: nil, at: now) == nil)
            #expect(ledger.begin(owner, at: now) && ledger.asking == [owner])
            ledger.finish(owner)
            #expect(ledger.asking.isEmpty && ledger.soonest(owner, from: nil, at: now + 60) == now + hour)
            #expect(ledger.soonest(owner, from: nil, at: now - 86400) == now - 86400 + hour)
            ledger.land(.failed(.refused), for: owner, at: now)
            #expect(ledger.soonest(owner, from: nil, at: now + 60) == now + 24 * hour)
            // Only told, not changed: the entry is as it was.
            #expect(ledger.times[owner]?.askedAt == now)
            // The switch off and on again leaves the pause.
            ledger.keep { _, _ in false }
            #expect(ledger.soonest(owner, from: nil, at: now + 60) == now + 24 * hour)
        }
    }

    @Test("a pause from a clock that was a year ahead lasts a day, not a year")
    func clockAhead() {
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            let ahead = now + 365 * 86400
            #expect(ledger.begin(owner, at: ahead))
            ledger.land(.failed(.refused), for: owner, at: ahead)
            #expect(!ledger.mayAsk(owner, from: nil, at: now))
            #expect(!ledger.mayAsk(owner, from: nil, at: now + 24 * hour - 1))
            #expect(ledger.mayAsk(owner, from: nil, at: now + 24 * hour))
        }
    }

    @Test("stuck is two hours of failures in a row, not one from before the Mac was closed")
    func stuck() {
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            #expect(!ledger.isStuck(owner, at: now))
            for minutes in [0.0, 70, 119] { ledger.fail(.offline, for: owner, at: now + minutes * 60) }
            #expect(!ledger.isStuck(owner, at: now + 119 * 60))
            ledger.fail(.offline, for: owner, at: now + 2 * hour)
            #expect(ledger.isStuck(owner, at: now + 2 * hour))
            // Two days later nobody has tried yet, and then once.
            let monday = now + 50 * hour
            #expect(!ledger.isStuck(owner, at: monday))
            ledger.fail(.offline, for: owner, at: monday)
            #expect(!ledger.isStuck(owner, at: monday))
            // An answer ends the run.
            for minutes in [60.0, 120] { ledger.fail(.offline, for: owner, at: monday + minutes * 60) }
            #expect(ledger.isStuck(owner, at: monday + 2 * hour))
            ledger.land(.known([]), for: owner, at: monday + 2 * hour)
            #expect(!ledger.isStuck(owner, at: monday + 2 * hour))
        }
        // The slowest pace there is, and a little late each time.
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            let pace = AdaptiveCadence.maxActiveInterval + 30
            for tick in [0.0, 1] { ledger.fail(.offline, for: owner, at: now + tick * pace) }
            #expect(ledger.isStuck(owner, at: now + pace) && ledger.isStuck(owner, at: now + 2 * pace - 1))
        }
        // Refused: it isn't asked for a day, so no failure follows the first.
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            #expect(ledger.begin(owner, at: now))
            ledger.land(.failed(.refused), for: owner, at: now)
            #expect(!ledger.isStuck(owner, at: now + 2 * hour - 1))
            #expect(ledger.isStuck(owner, at: now + 2 * hour) && ledger.isStuck(owner, at: now + 23 * hour))
            #expect(!ledger.isStuck(owner, at: now + 25 * hour))
        }
    }

    @Test("a refusal stays the reason while it lasts, whatever the connection does")
    func reasonStays() {
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            #expect(ledger.begin(owner, at: now))
            ledger.land(.failed(.tooOld), for: owner, at: now)
            ledger.noteOrdinary(.network, for: owner, at: now + hour)
            #expect(ledger.answers[owner]?.failure == .tooOld)
            ledger.noteOrdinary(.network, for: owner, at: now + 25 * hour)
            #expect(ledger.answers[owner]?.failure == .offline)
        }
    }

    @Test("what can't be written down isn't asked; what can't be read waits an hour")
    func files() throws {
        try withFolder { folder in
            // A file where the folder should be.
            try Data().write(to: folder)
            let blocked = SavedResetsLedger(directory: folder, now: now)
            #expect(!blocked.begin(owner, at: now))
            #expect(blocked.mayAsk(owner, from: nil, at: now))
            // The reason is told, or it would look like a wait without an end.
            #expect(blocked.answers[owner]?.failure == .notSaved && blocked.asking.isEmpty)
            // Trying in vain all the same, so an old answer doesn't stand for good.
            #expect(!blocked.begin(owner, at: now + 2 * hour))
            #expect(blocked.isStuck(owner, at: now + 2 * hour))
        }
        try withFolder { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{".utf8).write(to: folder.appending(path: "resets-request.json"))
            let ledger = SavedResetsLedger(directory: folder, now: now)
            #expect(!ledger.mayAsk(owner, from: nil, at: now + hour - 1))
            #expect(ledger.soonest(owner, from: nil, at: now) == now + hour)
            #expect(ledger.mayAsk(owner, from: nil, at: now + hour))
            #expect(ledger.begin(owner, at: now + hour))
            ledger.land(.known(two), for: owner, at: now + hour)
            for name in ["resets-request.json", "saved-resets.json"] {
                let attributes = try FileManager.default.attributesOfItem(
                    atPath: folder.appending(path: name).path)
                #expect(attributes[.posixPermissions] as? Int == 0o600)
            }
        }
    }

    @Test("a refusal keeps it quiet for a day, longer when the server says so")
    func refusals() {
        for (outcome, pause) in [
            (SavedResetsOutcome.failed(.refused), 24 * hour), (.failed(.tooOld), 24 * hour),
            (.failed(.refused, retryAfter: 60), 24 * hour), (.failed(.refused, retryAfter: 30 * hour), 30 * hour),
            (.failed(.notListed), 24 * hour), (.failed(.offline), hour), (.failed(.unreadable), hour),
            (.known([]), hour),
        ] {
            withFolder { folder in
                let ledger = SavedResetsLedger(directory: folder, now: now)
                #expect(ledger.begin(owner, at: now))
                ledger.land(outcome, for: owner, at: now)
                #expect(!ledger.mayAsk(owner, from: nil, at: now + pause - 1), "\(outcome)")
                #expect(ledger.mayAsk(owner, from: nil, at: now + pause), "\(outcome)")
            }
        }
    }

    @Test("unreadable twice in a row: once a day, also after a restart, until one can be read")
    func unreadableTwice() {
        withFolder { folder in
            var at = now
            @MainActor func ask(_ outcome: SavedResetsOutcome, nextAfter pause: TimeInterval) {
                let ledger = SavedResetsLedger(directory: folder, now: at)
                #expect(ledger.begin(owner, at: at))
                ledger.land(outcome, for: owner, at: at)
                // The reason stands for as long as the pause does.
                ledger.noteOrdinary(.network, for: owner, at: at + 300)
                #expect(ledger.soonest(owner, from: nil, at: at) == at + pause)
                if pause > hour { #expect(ledger.answers[owner]?.failure == .unreadable) }
                at += pause
            }
            ask(.failed(.unreadable), nextAfter: hour)
            ask(.failed(.offline), nextAfter: hour)
            ask(.failed(.unreadable), nextAfter: 24 * hour)
            ask(.failed(.unreadable), nextAfter: 24 * hour)
            ask(.known([]), nextAfter: hour)
            ask(.failed(.unreadable), nextAfter: hour)
        }
    }

    @Test("a failure keeps the last answer and the first time it failed")
    func keepsTheLast() {
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            ledger.land(.known(two), for: owner, at: now)
            ledger.fail(.offline, for: owner, at: now + hour)
            ledger.fail(.refused, for: owner, at: now + 2 * hour)
            let kept = SavedResetsLedger(directory: folder, now: now).answers[owner]
            #expect(kept == .init(
                resets: two, checkedAt: now, failingSince: now + hour, failure: .refused, newAt: now))
            ledger.land(.known([]), for: owner, at: now + 3 * hour)
            #expect(ledger.answers[owner] == .init(checkedAt: now + 3 * hour, newAt: now))
        }
    }

    @Test("a refused token: the next ordinary request says whether it was us or the sign-in")
    func signIn() {
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            #expect(ledger.begin(owner, at: now))
            ledger.land(.signInRefused, for: owner, at: now)
            // Nothing learned from a Mac without a connection.
            ledger.noteOrdinary(.network, for: owner, at: now + 300)
            ledger.noteOrdinary(nil, for: owner, at: now + 600)
            #expect(ledger.answers[owner]?.failure == .refused)
            #expect(!ledger.mayAsk(owner, from: nil, at: now + 24 * hour - 1))
            #expect(ledger.mayAsk(owner, from: nil, at: now + 24 * hour))
        }
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            #expect(ledger.begin(owner, at: now))
            ledger.land(.signInRefused, for: owner, at: now)
            ledger.noteOrdinary(.signInExpired, for: owner, at: now + 300)
            #expect(ledger.answers[owner]?.failure == .signInExpired)
            ledger.noteOrdinary(nil, for: owner, at: now + 600)
            #expect(ledger.mayAsk(owner, from: nil, at: now + hour))
        }
    }

    @Test("an ordinary 429 within the hour after ours pauses ours for a day; a later one doesn't")
    func ordinaryLimit() {
        for (delay, waits) in [(hour - 1, true), (hour, false)] {
            withFolder { folder in
                let ledger = SavedResetsLedger(directory: folder, now: now)
                #expect(ledger.begin(owner, at: now))
                ledger.land(.known(two), for: owner, at: now)
                ledger.noteOrdinary(.rateLimited(retryAfter: 5), for: owner, at: now + delay)
                #expect(ledger.mayAsk(owner, from: nil, at: now + delay + 2 * hour) != waits)
                #expect(ledger.answers[owner]?.resets == two)
            }
        }
    }

    @Test("a switch turned off takes the answer with it and leaves the times")
    func switchedOff() {
        withFolder { folder in
            let ledger = SavedResetsLedger(directory: folder, now: now)
            #expect(ledger.begin(owner, at: now))
            ledger.land(.known(two), for: owner, at: now)
            ledger.keep { who, _ in who == owner }
            #expect(ledger.answers[owner] != nil)
            ledger.keep { _, _ in false }
            #expect(ledger.answers.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "saved-resets.json").path))
            #expect(!ledger.mayAsk(owner, from: nil, at: now + 60))
            #expect(!SavedResetsLedger(directory: folder, now: now).mayAsk(owner, from: nil, at: now + 60))
        }
    }

    @Test("a sign-in is no more than a mark in the files")
    func opaque() {
        #expect(owner.count == 16 && !owner.contains("u|o"))
        #expect(owner != SavedResetsLedger.owner(of: "u|p"))
        #expect(owner == SavedResetsLedger.owner(of: "u|o"))
    }
}
