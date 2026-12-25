import Foundation
import Testing

@testable import UsageCore

/// On from the start, and nobody asked about before they were shown the
/// notice: the two stored values, who wins, and what a request finds.
@MainActor
@Suite("Saved resets: the switch", .serialized)
struct SavedResetsSwitchTests {
    private typealias Rig = SavedResetsEngineTests.Rig
    private let now = DigestQueryTests.iso("2027-01-10T08:00:00Z")
    private let a = SavedResetsLedger.owner(of: "u-a@example.com|o")
    private let b = SavedResetsLedger.owner(of: "u-b@example.com|o")
    private let wait = SavedResetsSwitch.wait

    private func stored(_ body: (UserDefaults, SavedResetsSwitch) throws -> Void) rethrows {
        let suite = "resets-switch-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults, SavedResetsSwitch(defaults))
    }

    /// As a build wrote it in which it was off until a person turned it on.
    private func turnOnByHand(_ signIn: String, folder: String = "default", in defaults: UserDefaults) {
        ProfileStore.save(
            ProfileStore.load(from: defaults) + [Profile(
                id: folder, providerID: "claude", home: nil, nickname: "Work", addedAt: now,
                savedResetsIdentityKey: signIn)],
            to: defaults)
    }

    // MARK: - The rule

    @Test("nothing stored, or nothing that can be understood: not shown, not asked")
    func nothingStored() {
        stored { defaults, switches in
            #expect(switches.standing(of: a) == .notShown && !switches.mayAsk(a, at: now))
            for junk in ["yes", 1, true] as [Any] {
                defaults.set(junk, forKey: "savedResetsFrom.\(a)")
                #expect(switches.standing(of: a) == .notShown && !switches.mayAsk(a, at: now))
            }
        }
    }

    @Test("off wins over the date and over an entry made by hand, whatever its value is")
    func offWins() {
        stored { defaults, switches in
            turnOnByHand("u-a@example.com|o", in: defaults)
            #expect(switches.noteShown(a, at: now))
            for value in [now, "?", false] as [Any] {
                defaults.set(value, forKey: "savedResetsOff.\(a)")
                #expect(switches.standing(of: a) == .turnedOff && !switches.mayAsk(a, at: now + 86400))
                #expect(!switches.noteShown(a, at: now))
                #expect(switches.standing(of: a) == .turnedOff)
            }
        }
    }

    @Test("shown: ten minutes from the first time, however often it is shown again")
    func shown() {
        stored { _, switches in
            #expect(switches.noteShown(a, at: now))
            #expect(switches.noteShown(a, at: now + 300))
            #expect(switches.standing(of: a) == .on(from: now + wait))
            #expect(!switches.mayAsk(a, at: now + wait - 1) && switches.mayAsk(a, at: now + wait))
            #expect(switches.standing(of: b) == .notShown)
        }
    }

    @Test("a clock that was ahead: the wait is ten minutes from now, never more, and never less than it was")
    func clockAhead() {
        stored { _, switches in
            #expect(switches.noteShown(a, at: now + 400 * 86400))
            switches.followClock(a, at: now)
            #expect(switches.standing(of: a) == .on(from: now + wait))
            switches.followClock(a, at: now + 60)
            #expect(switches.standing(of: a) == .on(from: now + wait))
            switches.followClock(b, at: now)
            #expect(switches.standing(of: b) == .notShown)
        }
    }

    @Test("by hand there is no wait; off, on by hand and off again")
    func byHand() {
        stored { _, switches in
            switches.turnOff(a, now: now)
            switches.turnOn(a, now: now)
            #expect(switches.mayAsk(a, at: now))
            switches.turnOff(a, now: now)
            #expect(switches.standing(of: a) == .turnedOff)
        }
        stored { _, switches in
            // A click ends the wait after the notice.
            _ = switches.noteShown(a, at: now)
            switches.turnOn(a, now: now + 5)
            #expect(switches.mayAsk(a, at: now + 5))
        }
    }

    @Test("turned on before these keys: goes on without a wait, for that sign-in alone, until the switch is used")
    func earlierEntry() {
        stored { defaults, switches in
            turnOnByHand("u-a@example.com|o", in: defaults)
            turnOnByHand("u-b@example.com|o", folder: "0f0f0f0f", in: defaults)
            #expect(switches.standing(of: a) == .on(from: nil) && switches.mayAsk(a, at: now))
            #expect(switches.standing(of: SavedResetsLedger.owner(of: "u-c|o")) == .notShown)
            switches.turnOff(a, now: now)
            // An older daemon reads only the entry, so it has to go.
            let left = ProfileStore.load(from: defaults)
            #expect(left.map(\.savedResetsIdentityKey) == [nil, "u-b@example.com|o"])
            #expect(left.map(\.nickname) == ["Work", "Work"])
            #expect(switches.standing(of: b) == .on(from: nil))
        }
    }

    @Test("A off, B on, A again: still off. The data deleted: shown again, but off stays off")
    func perSignIn() {
        stored { _, switches in
            switches.turnOff(a, now: now)
            switches.turnOn(b, now: now)
            #expect(switches.standing(of: a) == .turnedOff && switches.standing(of: b).isOn)
            switches.forget(a)
            switches.forget(b)
            #expect(switches.standing(of: a) == .turnedOff && switches.standing(of: b) == .notShown)
        }
    }

    @Test("the settings are lost: both values go, so nobody is asked and the notice comes again")
    func settingsLost() {
        let suite = "resets-switch-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let switches = SavedResetsSwitch(defaults)
        switches.turnOn(a, now: now)
        switches.turnOff(b, now: now)
        defaults.removePersistentDomain(forName: suite)
        #expect(switches.standing(of: a) == .notShown && switches.standing(of: b) == .notShown)
    }

    // MARK: - Through an engine

    @Test("not shown: never asked, and the digest says why; shown: not before ten minutes, then once")
    func engineWaits() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: nil)
        await rig.follow()
        #expect(rig.resetsAsked == 0 && rig.status?.offCaption == "not asked yet: read the notice first")

        #expect(rig.switches.noteShown(a, at: Date()))
        rig.engine.lookAtSavedResetsSwitch()
        await rig.follow()
        #expect(rig.resetsAsked == 0 && rig.status?.stateValue == .waiting)
        #expect(rig.status?.waitCaption?.hasPrefix("next check ") == true)
        // The next refresh comes when the wait ends, at the soonest.
        let from = try #require(rig.switches.standing(of: a).from)
        #expect(try #require(rig.status?.nextCheckAt) >= from)
        #expect(rig.engine.savedResetsDue(at: Date()) == from)

        rig.settings.set(Date() - 1, forKey: "savedResetsFrom.\(a)")
        await rig.follow()
        await rig.follow()
        #expect(rig.resetsAsked == 1 && rig.status?.stateValue == .known)
    }

    @Test("turned off by another process at the last moment, also as the token is read: nothing is sent")
    func offBeforeSending() async throws {
        for asTheTokenIsRead in [false, true] {
            let rig = try Rig()
            defer { rig.teardown() }
            try await rig.start(allowed: Rig.signIn, beforeScan: { _ in rig.switches.turnOff(a) })
            rig.allow(Rig.signIn)
            let turnOff: @Sendable () -> Void = { [switches = rig.switches, a] in switches.turnOff(a) }
            if asTheTokenIsRead {
                rig.onToken.value = turnOff
            } else {
                // The last look before asking is the host's; this is after it.
                rig.engine.willAskForSavedResets = turnOff
            }
            await rig.follow()
            #expect(rig.resetsAsked == 0 && rig.switches.standing(of: a) == .turnedOff)
        }
    }

    @Test("the Mac's clock put forward in the ten minutes doesn't end them; a click does")
    func clockPutForward() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "reading-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = SavedResetsLedger(directory: folder, now: now)
        var seconds: TimeInterval = 1000
        ledger.steady = { seconds }
        let from = now + wait
        ledger.noteReading(a, until: from, at: now)
        #expect(!ledger.mayAsk(a, from: from, at: from - 1) && ledger.soonest(a, from: from, at: now) == from)
        seconds += 60
        #expect(!ledger.mayAsk(a, from: from, at: from + 86400))
        #expect(ledger.soonest(a, from: from, at: from + 86400) == from + 86400 + wait - 60)
        // Said again, as at every look: the same wait.
        ledger.noteReading(a, until: from, at: now + 60)
        #expect(ledger.mayAsk(a, from: now + 60, at: now + 60) && ledger.mayAsk(b, from: from, at: from))
        seconds += wait - 60
        #expect(ledger.mayAsk(a, from: from, at: from))
        // The settings were lost and it was shown again: ten minutes of its own.
        let again = from + 86400 + wait
        ledger.noteReading(a, until: again, at: from + 86400)
        #expect(!ledger.mayAsk(a, from: again, at: again))
        seconds += wait
        #expect(ledger.mayAsk(a, from: again, at: again))
    }

    @Test("a clock that falls back and is put right again: still ten minutes")
    func clockThereAndBack() {
        stored { _, switches in
            let folder = FileManager.default.temporaryDirectory.appending(path: "reading-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let ledger = SavedResetsLedger(directory: folder, now: now)
            var seconds: TimeInterval = 0
            ledger.steady = { seconds }
            /// What the host does at every look.
            @MainActor func look(at date: Date) {
                if let from = switches.followClock(a, at: date) { ledger.noteReading(a, until: from, at: date) }
            }
            #expect(switches.noteShown(a, at: now))
            look(at: now)
            seconds = 60
            look(at: now - 86400)
            seconds = 180
            look(at: now + 180)
            let from = switches.standing(of: a).from
            #expect(!ledger.mayAsk(a, from: from, at: now + 180) && !ledger.mayAsk(a, from: from, at: now + wait - 2))
            seconds = wait
            #expect(ledger.mayAsk(a, from: from, at: now + wait))
        }
    }

    @Test("somebody else signs in: their own notice first, and the first one's answers stay")
    func nextSignIn() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: Rig.signIn)
        await rig.follow()
        #expect(rig.resetsAsked == 1)
        try rig.signIn("b@example.com")
        rig.engine.observeAccountIdentity(now: Date() + 60)
        #expect(rig.status?.offReason == .notShown)
        await rig.follow()
        #expect(rig.resetsAsked == 1 && rig.services.savedResets.answers[a] != nil)
        try FileManager.default.removeItem(at: rig.home.identityFileURL)
        rig.engine.observeAccountIdentity(now: Date() + 120)
        #expect(rig.status?.offReason == .noSignIn && rig.status?.offCaption == nil)
    }
}
