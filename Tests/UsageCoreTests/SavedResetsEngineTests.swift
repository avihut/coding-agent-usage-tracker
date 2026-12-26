import Foundation
import Testing

@testable import UsageCore

/// The request through a real engine: when it goes out, when it
/// doesn't, and that nothing of it reaches the limits. The network is a
/// stand-in, the accounts and answers are invented.
@MainActor
@Suite("Saved resets: engine", .serialized)
struct SavedResetsEngineTests {
    @MainActor final class Rig {
        let root = FileManager.default.temporaryDirectory.appending(path: "resets-engine-\(UUID().uuidString)")
        let suite = "resets-engine-\(UUID().uuidString)"
        let token = uniqueToken()
        let published = Box<LiveState?>(nil)
        /// What each digest said about the wait, in order.
        let waits = Box<[String?]>([])
        /// (user agent, whether it was the request for resets), in order.
        let requests = Box<[(agent: String, resets: Bool)]>([])
        let answer = Box<(Int, Data)>((200, SavedResetsRequestTests.answer([])))
        let delay = Box<TimeInterval>(0)
        let ordinary = Box<Int>(200)
        /// Runs as the token is read.
        let onToken = Box<(@Sendable () -> Void)?>(nil)
        /// The engine's clock; nil is the real one.
        let now = Box<Date?>(nil)
        private(set) var engine: UsageEngine!
        private(set) var services: ProviderServices!

        static let signIn = "u-a@example.com|o"

        var roots: StorageScope.Roots {
            StorageScope.Roots(support: root.appending(path: "support"), caches: root.appending(path: "caches"))
        }
        var home: ClaudeHome { ClaudeHome.standard(userHome: root.appending(path: "home")) }

        /// `versions` ran in a terminal here a moment ago.
        init(versions: [String] = ["2.1.99", "2.1.100"]) throws {
            StubURLProtocol.register(token: token) { [requests, answer, delay, ordinary] request in
                let isResets = request.url?.query()?.contains("cedar_ember") == true
                requests.mutate {
                    $0.append((request.value(forHTTPHeaderField: "User-Agent") ?? "", isResets))
                }
                Thread.sleep(forTimeInterval: delay.value)
                return isResets ? answer.value : (ordinary.value, loadFixture("real-2026-08-07"))
            }
            try signIn("a@example.com")
            let project = home.directory.appending(path: "projects/-p")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let stamp = Date().addingTimeInterval(-600).ISO8601Format()
            for version in versions {
                let line = #"{"type":"user","timestamp":"\#(stamp)","entrypoint":"cli","cwd":"/p","#
                    + #""version":"\#(version)","message":{"role":"user","content":"hello"}}"# + "\n"
                try Data(line.utf8).write(to: project.appending(path: "\(UUID().uuidString.lowercased()).jsonl"))
            }
        }

        func signIn(_ email: String) throws {
            try FileManager.default.createDirectory(at: home.directory, withIntermediateDirectories: true)
            try PromotionTests.record(email: email) { $0 = [:] }.write(to: home.identityFileURL)
        }

        var settings: UserDefaults { UserDefaults(suiteName: suite)! }
        var switches: SavedResetsSwitch { SavedResetsSwitch(settings) }

        /// A click on the switch: on for that sign-in, or off for ours.
        func allow(_ signIn: String?, now: Date = Date()) {
            if let signIn {
                switches.turnOn(SavedResetsLedger.owner(of: signIn))
            } else {
                switches.turnOff(SavedResetsLedger.owner(of: Self.signIn))
            }
            engine.lookAtSavedResetsSwitch(now: now)
        }

        /// `beforeScan` runs before the engine's first scan can land.
        func start(
            allowed: String?, launchDelay: TimeInterval = 0, beforeScan: @MainActor (UsageEngine) async -> Void = { _ in }
        ) async throws {
            engine?.shutdown()
            if let allowed { switches.turnOn(SavedResetsLedger.owner(of: allowed)) }
            let provider = ClaudeProvider(
                home: home,
                credentials: CredentialChain(sources: [WatchedCredentialSource(token: token, onToken: onToken)]),
                client: stubbedClient())
            services = ProviderServices(
                provider: provider, bundleID: "com.test.resets", roots: roots, pollsStatus: false)
            let box = published, waits = waits, now = now
            engine = UsageEngine(
                provider: provider, profileID: "default", services: services,
                defaults: settings, bundleID: "com.test.resets", roots: roots,
                host: .daemon, launchDelay: launchDelay, clock: { now.value ?? Date() },
                publish: { state in
                    box.value = state
                    waits.mutate { $0.append(state.engine.savedResets?.waitCaption) }
                })
            await beforeScan(engine)
            // The engine asks by itself too, as soon as it has started. While
            // that request is out `follow` returns at once, before its answer.
            // Going on without it, a test would get that answer in the middle.
            try await wait(orFail: "the engine never finished its start") {
                engine.sessionsIndexed && engine.state.snapshot != nil && engine.savedResetsTurn == nil
            }
        }

        /// Until `isDone`, however slow the machine is. The limit is only for
        /// what never comes, and then the test ends here and says what it was.
        func wait(orFail never: Comment, _ isDone: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(180)
            while !isDone() {
                try #require(ContinuousClock.now < limit, never)
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        /// What follows an ordinary request that went as `state` says.
        func follow(_ state: DisplayState? = nil) async {
            await engine.askForSavedResets(after: state ?? engine.state)
        }

        var resetsAsked: Int { requests.value.filter(\.resets).count }
        var ordinaryAsked: Int { requests.value.count - resetsAsked }
        var status: SavedResetsStatus? { published.value?.engine.savedResets }

        func teardown() {
            engine?.shutdown()
            UserDefaults().removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }

        var written: [URL] {
            ((try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? [])
                .map { root.appending(path: $0) }
                .filter { !$0.hasDirectoryPath && !$0.path.contains("/home/") }
        }
    }

    private struct WatchedCredentialSource: CredentialSource {
        let name = "stub"
        let token: String
        let onToken: Box<(@Sendable () -> Void)?>

        func readCredential() throws -> Credential {
            onToken.value?()
            return Credential(accessToken: token, sourceName: name)
        }
    }

    private let one = [SavedResetsRequestTests.grant(["seven_day"], left: 2, ends: "2099-02-03T03:30:00Z")]

    @Test("off: never asked, and the digest says off")
    func off() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: nil)
        await rig.follow()
        #expect(rig.resetsAsked == 0)
        #expect(rig.requests.value.allSatisfy { $0.agent == AppIdentity.userAgent })
        #expect(rig.status == SavedResetsStatus(state: .off, offBecause: .notShown))
    }

    @Test("on: once, after the ordinary one, in Claude Code's name; no id is kept anywhere")
    func on() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        rig.answer.value = (200, SavedResetsRequestTests.answer(one))
        try await rig.start(allowed: Rig.signIn)
        await rig.follow()
        await rig.follow()
        #expect(rig.resetsAsked == 1)
        let requests = rig.requests.value
        #expect(requests.first?.resets == false)
        #expect(requests.filter(\.resets).map(\.agent) == ["claude-cli/2.1.100 (external, cli)"])
        #expect(requests.filter { !$0.resets }.allSatisfy { $0.agent == AppIdentity.userAgent })
        let status = try #require(rig.status)
        #expect(status.stateValue == .known)
        #expect(status.groups.map(\.count) == [2] && status.groups.map(\.kind) == ["weekly"])
        #expect(status.owner == SavedResetsLedger.owner(of: Rig.signIn))

        rig.engine.shutdown()
        #expect(rig.written.contains { $0.lastPathComponent == "saved-resets.json" })
        var texts = rig.written.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        texts.append(String(decoding: try LiveState.encoder().encode(#require(rig.published.value)), as: UTF8.self))
        for text in texts {
            #expect(!text.contains(SavedResetsRequestTests.marker))
            #expect(!text.contains(rig.token))
        }

        // A restart within the hour keeps the answer and doesn't ask.
        try await rig.start(allowed: Rig.signIn)
        await rig.follow()
        #expect(rig.resetsAsked == 1)
        #expect(rig.status?.groups.map(\.count) == [2])
    }

    @Test("an ordinary request that failed is followed by none")
    func ordinaryFailed() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: nil)
        let snapshot = try #require(rig.engine.state.snapshot)
        rig.allow(Rig.signIn)
        for error in [UsageError.network, .rateLimited(retryAfter: nil), .signInExpired, .http(500)] {
            await rig.follow(.cached(snapshot, error: error))
            await rig.follow(.unavailable(error))
        }
        #expect(rig.resetsAsked == 0)
        #expect(rig.status?.stateValue == .cantCheck)
        await rig.follow(.live(snapshot))
        #expect(rig.resetsAsked == 1)
        #expect(rig.status?.stateValue == .known)
    }

    @Test("our refusal says so and leaves the limits as they were")
    func refused() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        rig.answer.value = (429, Data())
        // The scan lands before the limits, so the engine asks by itself.
        rig.delay.value = 0.2
        try await rig.start(allowed: Rig.signIn)
        await rig.follow()
        #expect(rig.resetsAsked == 1)
        #expect(rig.status?.problem?.cause == "refused")
        #expect(rig.status?.problem?.nextTryAt != nil)
        #expect(rig.engine.state.error == nil && rig.engine.state.snapshot != nil)
        #expect(rig.published.value?.engine.backoffUntil == nil)
    }

    @Test("no version seen lately: nothing is asked, and it says why")
    func noVersion() async throws {
        let rig = try Rig(versions: [])
        defer { rig.teardown() }
        try await rig.start(allowed: Rig.signIn)
        await rig.follow()
        #expect(rig.resetsAsked == 0)
        #expect(rig.status?.problem?.cause == "noVersion")
    }

    @Test("somebody else signed in: it is off for them, at once")
    func otherSignIn() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: "somebody|else")
        await rig.follow()
        #expect(rig.resetsAsked == 0 && rig.status?.stateValue == .off)
        // Allowed, but the file already names the next one.
        try rig.signIn("b@example.com")
        rig.allow(Rig.signIn)
        await rig.follow()
        #expect(rig.resetsAsked == 0)
    }

    @Test("somebody else signs in while the request is out: their answer isn't kept")
    func signInMeanwhile() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        rig.answer.value = (200, SavedResetsRequestTests.answer(one))
        rig.delay.value = 0.4
        try await rig.start(allowed: nil)
        rig.allow(Rig.signIn)
        let asking = Task { await rig.follow() }
        while rig.resetsAsked == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try rig.signIn("b@example.com")
        await asking.value
        #expect(rig.services.savedResets.answers.isEmpty)
        #expect(rig.services.savedResets.times.values.allSatisfy { $0.pausedUntil == nil })
    }

    @Test("the same with a refusal: it is a refusal whoever is signed in by then")
    func refusedMeanwhile() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        rig.answer.value = (429, Data())
        rig.delay.value = 0.4
        try await rig.start(allowed: nil)
        rig.allow(Rig.signIn)
        let asking = Task { await rig.follow() }
        while rig.resetsAsked == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try rig.signIn("b@example.com")
        await asking.value
        #expect(rig.services.savedResets.answers.isEmpty)
        #expect(rig.services.savedResets.times.values.first?.pausedUntil != nil)
    }

    @Test("whose token it is, is read after the token; a switch turned off unheard is read before")
    func lastLook() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        try await rig.start(allowed: nil)
        let source = try #require(rig.engine.provider.savedResets)
        let outcome = await rig.engine.service.savedResets(
            from: source, version: "2.1.100", isTheirs: { false })
        #expect(outcome == nil && rig.resetsAsked == 0)

        rig.engine.willAskForSavedResets = { [weak rig] in rig?.allow(nil) }
        rig.allow(Rig.signIn)
        await rig.follow()
        #expect(rig.resetsAsked == 0 && rig.status?.stateValue == .off)
    }

    @Test("turned off while the request is out: it's taken back, nothing is kept, and the hour still counts")
    func offMeanwhile() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        rig.answer.value = (200, SavedResetsRequestTests.answer(one))
        rig.delay.value = 5
        try await rig.start(allowed: nil)
        rig.allow(Rig.signIn)
        let asking = Task { await rig.follow() }
        while rig.resetsAsked == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let begun = ContinuousClock.now
        rig.allow(nil)
        // On again before the first one is over: that isn't a failure.
        rig.allow(Rig.signIn)
        await asking.value
        #expect(ContinuousClock.now - begun < .seconds(3))
        let ledger = rig.services.savedResets
        #expect(ledger.answers.isEmpty && ledger.times.count == 1 && rig.status?.stateValue == .waiting)
        await rig.follow()
        #expect(rig.resetsAsked == 1)
    }

    @Test("what the list holds is a notice, moved on by the clock; the switch takes it away")
    func notices() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        rig.answer.value = (200, SavedResetsRequestTests.answer(one))
        try await rig.start(allowed: Rig.signIn)
        await rig.follow()
        func saved() -> [Notice] { rig.services.notices.notices.filter(\.isSavedReset) }
        #expect(saved().map(\.kindValue) == [.resetAvailable])
        // No request needed: any tick of the engine will do.
        let end = try #require(saved().first?.expiresAt)
        rig.engine.noteSavedResets(now: end - 2 * 3600)
        #expect(saved().filter(\.isPending).map(\.savedReset?.step) == [3])
        // Whoever else is signed in now, it isn't theirs to take away.
        try rig.signIn("b@example.com")
        rig.engine.observeAccountIdentity(now: Date() + 60)
        #expect(rig.status?.offReason == .notShown && !saved().isEmpty)
    }

    @Test("turned off: the answer is gone, turned on again: still not before the hour")
    func offAgain() async throws {
        let rig = try Rig()
        defer { rig.teardown() }
        rig.answer.value = (200, SavedResetsRequestTests.answer(one))
        try await rig.start(allowed: Rig.signIn)
        await rig.follow()
        rig.allow(nil)
        rig.services.savedResets.keep { _, _ in false }
        #expect(rig.status?.stateValue == .off)
        #expect(!rig.written.contains { $0.lastPathComponent == "saved-resets.json" })
        rig.allow(Rig.signIn)
        await rig.follow()
        #expect(rig.resetsAsked == 1)
        #expect(rig.status?.stateValue == .waiting)
    }
}
