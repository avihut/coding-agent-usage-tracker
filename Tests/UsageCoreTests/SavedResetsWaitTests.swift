import Foundation
import Testing

@testable import UsageCore

/// The wait for the first answer about saved resets: every way into it ends in
/// an answer, a time or a reason, and a click makes it short without ever
/// polling faster than the floor. The network is a stand-in.
@MainActor
@Suite("Saved resets: wait", .serialized)
struct SavedResetsWaitTests {
    private typealias Rig = SavedResetsEngineTests.Rig
    private let owner = SavedResetsLedger.owner(of: "u-a@example.com|o")
    private let hour: TimeInterval = 3600

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    /// Started with the switch off, at the slowest pace there is.
    private func quietRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: nil)
        // The launch refresh is over altogether.
        #expect(await eventually { rig.engine.savedResetsTurn == nil })
        rig.engine.setActiveInterval(AdaptiveCadence.maxActiveInterval)
        #expect(rig.ordinaryAsked == 1)
        try await body(rig)
    }

    private func wait(_ rig: Rig) -> TimeInterval { rig.engine.nextRefreshAt?.timeIntervalSinceNow ?? .infinity }

    // MARK: - The click

    @Test("on, past the floor: an ordinary refresh at once, the request after it, and \"checking…\" meanwhile")
    func atOnce() async throws {
        try await quietRig { rig in
            rig.waits.value = []
            rig.engine.allowSavedResets(for: Rig.signIn, now: Date() + TriggerGate.floor + 1)
            #expect(rig.status?.waitCaption == "checking…")
            #expect(await eventually { rig.status?.stateValue == .known })
            #expect(rig.ordinaryAsked == 2 && rig.resetsAsked == 1)
            // Not one digest in between that was blank or promised a time.
            #expect(Set(rig.waits.value.prefix { $0 != nil }) == ["checking…"])
            #expect(await eventually { rig.engine.savedResetsTurn == nil })
            #expect(self.wait(rig) > hour)
        }
    }

    @Test("on, inside the floor: nothing at once, and the next refresh when the floor ends")
    func insideTheFloor() async throws {
        try await quietRig { rig in
            #expect(self.wait(rig) > hour)
            rig.engine.allowSavedResets(for: Rig.signIn)
            #expect(rig.requests.value.count == 1 && !rig.engine.isRefreshing)
            #expect(self.wait(rig) <= TriggerGate.floor + 1 && self.wait(rig) > TriggerGate.floor - 60)
            #expect(rig.status?.nextCheckAt == rig.engine.nextRefreshAt)
            #expect(rig.status?.waitCaption?.hasPrefix("next check ") == true)
        }
    }

    @Test("on, while a backoff is running: it is left alone, and the wait ends with it")
    func backoff() async throws {
        try await quietRig { rig in
            rig.ordinary.value = 429
            rig.engine.refresh(.activity, now: Date() + TriggerGate.floor + 1)
            #expect(await eventually { rig.published.value?.engine.backoffUntil != nil })
            #expect(await eventually { rig.engine.savedResetsTurn == nil })
            let until = try #require(rig.published.value?.engine.backoffUntil)
            rig.engine.allowSavedResets(for: Rig.signIn, now: until - 1)
            #expect(rig.ordinaryAsked == 2 && !rig.engine.isRefreshing)
            let next = try #require(rig.status?.nextCheckAt)
            #expect(abs(next.timeIntervalSince(until)) < 2)
        }
    }

    @Test("a launch with the switch on: one refresh, one request, though the engine is told again")
    func launch() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: Rig.signIn) { engine in
            // Being refreshed, but nothing can be asked before the scan.
            let status = engine.savedResetsStatus(now: Date())
            #expect(engine.savedResetsTurn != nil && status?.waitLine(at: Date()) == "not checked yet")
        }
        rig.engine.allowSavedResets(for: Rig.signIn, now: Date() + hour)
        await rig.follow()
        #expect(await eventually { rig.status?.stateValue == .known })
        #expect(rig.ordinaryAsked == 1 && rig.resetsAsked == 1)
    }

    @Test("off: no refresh, and the next one stays where it was")
    func off() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: Rig.signIn)
        await rig.follow()
        #expect(await eventually { rig.engine.savedResetsTurn == nil && rig.status?.stateValue == .known })
        let next = rig.engine.nextRefreshAt
        rig.engine.allowSavedResets(for: nil, now: Date() + hour)
        #expect(rig.ordinaryAsked == 1 && !rig.engine.isRefreshing && rig.engine.nextRefreshAt == next)
        #expect(rig.status == SavedResetsStatus(state: .off))
    }

    // MARK: - Hurrying never holds the limits up

    /// Owed later than the next refresh, which is where counting the interval
    /// again would push it away: for the rest of the hour, and for a day.
    @Test("owed, but not yet: neither the click nor a scan moves the next refresh back", arguments: [false, true])
    func onlySooner(isPaused: Bool) async throws {
        try await quietRig { rig in
            let ledger = rig.services.savedResets
            #expect(ledger.begin(self.owner, at: Date() - 600))
            ledger.finish(self.owner)
            if isPaused { ledger.rest(after: .failed(.refused, retryAfter: nil), for: self.owner, at: Date()) }
            rig.engine.setActiveInterval(900)
            let next = try #require(rig.engine.nextRefreshAt)
            try await Task.sleep(for: .milliseconds(50))
            rig.engine.allowSavedResets(for: Rig.signIn)
            #expect(rig.status?.stateValue == .waiting && rig.engine.nextRefreshAt == next)
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(50))
                rig.engine.noteSessionsRead()
                rig.engine.endSavedResetsTurn()
                #expect(rig.engine.nextRefreshAt == next)
            }
            #expect(rig.ordinaryAsked == 1)
        }
    }

    @Test("the refresh that brings the answer isn't followed by one in a hurry")
    func noSecondHurry() async throws {
        try await quietRig { rig in
            rig.engine.allowSavedResets(for: Rig.signIn)
            rig.services.savedResets.fail(.stillReading, for: self.owner, at: Date())
            rig.engine.refresh(.activity, now: Date() + TriggerGate.floor + 1)
            #expect(await eventually { rig.status?.stateValue == .known && rig.engine.savedResetsTurn == nil })
            #expect(self.wait(rig) > hour)
        }
    }

    @Test("nobody waits: a refresh writes no digest more than it did")
    func noExtraDigests() async throws {
        try await quietRig { rig in
            let turn = {
                let before = rig.waits.value.count
                rig.engine.beginSavedResetsTurn()
                rig.engine.noteSessionsRead()
                rig.engine.endSavedResetsTurn()
                return rig.waits.value.count - before
            }
            #expect(turn() == 0)
            rig.engine.allowSavedResets(for: Rig.signIn)
            await rig.follow()
            #expect(rig.status?.stateValue == .known)
            #expect(turn() == 0)
        }
    }

    // MARK: - The ways into the wait

    @Test("off and on again within the hour: when it is asked next, a refresh then, and none for nothing now")
    func withinTheHour() async throws {
        try await quietRig { rig in
            let ledger = rig.services.savedResets, asked = Date() - 600
            #expect(ledger.begin(self.owner, at: asked))
            ledger.finish(self.owner)
            rig.engine.allowSavedResets(for: Rig.signIn, now: Date() + TriggerGate.floor + 1)
            #expect(rig.ordinaryAsked == 1 && !rig.engine.isRefreshing)
            let next = try #require(rig.status?.nextCheckAt)
            #expect(abs(next.timeIntervalSince(asked + hour)) < 2)
            #expect(next == rig.engine.nextRefreshAt)
        }
    }

    @Test("the times can't be read: the hour from the start is told")
    func unreadableTimes() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        let folder = StorageScope.providerDirectory(
            bundleID: "com.test.resets", providerID: "claude", roots: rig.roots)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: folder.appending(path: "resets-request.json"))
        try await rig.start(allowed: Rig.signIn)
        await rig.follow()
        #expect(await eventually { rig.engine.savedResetsTurn == nil })
        #expect(rig.resetsAsked == 0)
        let left = try #require(rig.status?.nextCheckAt).timeIntervalSinceNow
        #expect(left > hour - 120 && left <= hour)
    }

    @Test("the time can't be written down: that is a reason, not a wait")
    func cantWrite() async throws {
        try await quietRig { rig in
            let folder = StorageScope.providerDirectory(
                bundleID: "com.test.resets", providerID: "claude", roots: rig.roots)
            try FileManager.default.createDirectory(
                at: folder.appending(path: "resets-request.json/in-the-way"), withIntermediateDirectories: true)
            rig.engine.allowSavedResets(for: Rig.signIn)
            await rig.follow()
            rig.engine.endSavedResetsTurn()
            #expect(rig.resetsAsked == 0)
            #expect(rig.status?.stateValue == .cantCheck && rig.status?.problem?.cause == "notSaved")
        }
    }

    @Test("the first scan: a start, then after ten minutes the reason, and not a refresh more than needed")
    func firstScan() async throws {
        try await quietRig { rig in
            rig.engine.allowSavedResets(for: Rig.signIn)
            let now = Date()
            rig.engine.holdSavedResets(for: self.owner, at: now)
            rig.engine.holdSavedResets(for: self.owner, at: now + UsageEngine.scanPatience - 1)
            rig.engine.publishSavedResetsChange()
            #expect(rig.status?.stateValue == .waiting)
            rig.engine.holdSavedResets(for: self.owner, at: now + UsageEngine.scanPatience)
            rig.engine.publishSavedResetsChange()
            #expect(rig.status?.problem?.cause == "stillReading")
            #expect(rig.ordinaryAsked == 1)
        }
    }

    @Test("the first scan lands after the limits: a refresh follows it, however far off the next one was",
          arguments: [false, true])
    func scanLandsLater(isHeld: Bool) async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        // Leaves limits in the cache.
        try await rig.start(allowed: nil)
        // Within the host's stagger only what was held back may hurry.
        try await rig.start(allowed: Rig.signIn, launchDelay: isHeld ? 100 : hour) { engine in
            if isHeld { await rig.follow() }
            #expect(!engine.sessionsIndexed && (engine.savedResetsHeldSince != nil) == isHeld)
        }
        #expect(await eventually { rig.status?.stateValue == .known })
        #expect(rig.ordinaryAsked == 2 && rig.resetsAsked == 1 && rig.engine.savedResetsHeldSince == nil)
    }

    @Test("a launch poll still to come keeps its place in the stagger")
    func staggered() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: nil)
        try await rig.start(allowed: Rig.signIn, launchDelay: 100)
        #expect(await eventually { rig.status?.waitCaption?.hasPrefix("next check ") == true })
        #expect(rig.ordinaryAsked == 1 && self.wait(rig) <= 100)
    }

    @Test("a request still out is joined by no other, however long ago it began")
    func oneAtATime() async throws {
        try await quietRig { rig in
            rig.engine.allowSavedResets(for: Rig.signIn)
            #expect(rig.services.savedResets.begin(self.owner, at: Date() - 9 * hour))
            await rig.follow()
            #expect(rig.resetsAsked == 0)
            rig.services.savedResets.finish(self.owner)
            await rig.follow()
            #expect(rig.resetsAsked == 1)
        }
    }

    @Test("an old \"none\" after days with the Mac off: being asked, then the answer")
    func oldNone() async throws {
        try await quietRig { rig in
            rig.services.savedResets.land(.known([]), for: self.owner, at: Date() - 3 * 86400)
            rig.waits.value = []
            rig.engine.allowSavedResets(for: Rig.signIn, now: Date() + TriggerGate.floor + 1)
            #expect(rig.status?.waitLine(at: Date()) == "checking…")
            #expect(await eventually { rig.status?.stateValue == .known })
            #expect(rig.status?.isKnown(at: Date()) == true && rig.resetsAsked == 1)
        }
    }

    @Test("every ordinary failure of a waiting account is a reason")
    func ordinaryFailures() async throws {
        for error in [
            UsageError.network, .http(500), .rateLimited(retryAfter: nil), .signInExpired, .noCredentials,
            .keychainDenied, .credentialsUnreadable, .schema, .paymentLapsed,
        ] {
            try await quietRig { rig in
                rig.engine.allowSavedResets(for: Rig.signIn)
                #expect(rig.status?.stateValue == .waiting)
                await rig.follow(.unavailable(error))
                #expect(rig.status?.stateValue == .cantCheck, "\(error)")
            }
        }
    }

    @Test("somebody else signs in while it is asked: \"checking…\" ends with the request")
    func signInMeanwhile() async throws {
        try await quietRig { rig in
            rig.delay.value = 0.4
            rig.engine.allowSavedResets(for: Rig.signIn)
            let asking = Task { await rig.follow() }
            #expect(await eventually { rig.resetsAsked == 1 })
            rig.engine.publishSavedResetsChange()
            #expect(rig.status?.waitCaption == "checking…")
            try rig.signIn("b@example.com")
            await asking.value
            rig.engine.endSavedResetsTurn()
            #expect(rig.services.savedResets.asking.isEmpty)
            #expect(rig.status?.waitCaption != "checking…")
        }
    }
}
