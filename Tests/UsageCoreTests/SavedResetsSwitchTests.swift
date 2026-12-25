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

    @Test("turned off by another process as the token is read: nothing is sent")
    func offBeforeSending() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: Rig.signIn, beforeScan: { _ in rig.switches.turnOff(a) })
        rig.allow(Rig.signIn)
        // The last look before asking is the host's; this is after it.
        rig.engine.willAskForSavedResets = { [weak rig] in rig?.switches.turnOff(self.a) }
        await rig.follow()
        #expect(rig.resetsAsked == 0)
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
