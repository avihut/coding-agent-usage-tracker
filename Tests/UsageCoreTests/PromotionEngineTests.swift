import Foundation
import Testing

@testable import UsageCore

/// Promotions through a real engine: a home of its own, a stubbed endpoint,
/// and the files the engine keeps, across restarts.
@MainActor
@Suite("Promotions: engine", .serialized)
struct PromotionEngineTests {
    private static let weekly = "Weekly · all models"

    @MainActor private final class Rig {
        let root = FileManager.default.temporaryDirectory.appending(path: "promo-engine-\(UUID().uuidString)")
        let suite = "promo-engine-\(UUID().uuidString)"
        let token = uniqueToken()
        let published = Box<LiveState?>(nil)
        private(set) var engine: UsageEngine!

        var roots: StorageScope.Roots {
            StorageScope.Roots(support: root.appending(path: "support"), caches: root.appending(path: "caches"))
        }
        var support: URL {
            StorageScope.supportDirectory(
                bundleID: "com.test.promo", providerID: "claude", profileID: "default", roots: roots)
        }
        private var home: ClaudeHome { ClaudeHome.standard(userHome: root.appending(path: "home")) }

        init(record: Data) throws {
            StubURLProtocol.register(token: token) { _ in (200, loadFixture("real-2026-08-07")) }
            try write(record)
        }

        func write(_ record: Data) throws {
            try FileManager.default.createDirectory(at: home.directory, withIntermediateDirectories: true)
            try record.write(to: home.identityFileURL)
        }

        /// A new engine over the same files, as after a restart.
        func start() {
            engine?.shutdown()
            published.value = nil
            let provider = ClaudeProvider(
                home: home,
                credentials: CredentialChain(sources: [StubCredentialSource(result: .success(token))]),
                client: stubbedClient())
            let box = published
            engine = UsageEngine(
                provider: provider, profileID: "default",
                services: ProviderServices(
                    provider: provider, bundleID: "com.test.promo", roots: roots, pollsStatus: false),
                defaults: UserDefaults(suiteName: suite)!, bundleID: "com.test.promo", roots: roots,
                host: .daemon, publish: { box.value = $0 })
        }

        func look(_ promotions: [Promotion], writtenAt: Date, at now: Date) {
            _ = engine.notePromotions(
                AccountRecord(
                    identity: AccountIdentity(accountUuid: "u", organizationUuid: "o"),
                    promotions: PromotionReading(promotions: promotions, writtenAt: writtenAt)),
                epochs: [], now: now)
        }

        var pending: [Notice] { engine.services.notices.pending }

        func teardown() {
            engine?.shutdown()
            UserDefaults().removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    /// The capture, its offer moved to run around the real clock.
    private func running(writtenAt: Date = Date()) throws -> Data {
        try PromotionTests.record(writtenAt: writtenAt) { flags in
            var entry = flags["tengu_goofy_hippo"] as? [String: Any] ?? [:]
            let iso = ISO8601DateFormatter()
            entry["from"] = iso.string(from: Date().addingTimeInterval(-3 * 86400))
            entry["to"] = iso.string(from: Date().addingTimeInterval(11 * 86400))
            flags["tengu_goofy_hippo"] = entry
        }
    }

    private func signedInOnly() throws -> Data { try PromotionTests.record { $0 = [:] } }

    @Test("the record's offer reaches the digest and the notices, its id nowhere")
    func endToEnd() async throws {
        let rig = try Rig(record: running())
        defer { rig.teardown() }
        rig.start()
        #expect(await eventually { rig.published.value?.engine.fetchedAt != nil })
        let digest = try #require(rig.published.value)
        #expect(digest.engine.promotions?.map(\.caption) == ["Up to 2x usage"])
        #expect(rig.engine.runningPromotions().map(\.label) == ["Up to 2x"])
        #expect(rig.pending.map(\.kind) == ["promotion"])

        rig.engine.shutdown()
        let written = try FileManager.default.subpathsOfDirectory(atPath: rig.roots.support.path)
            .map { rig.roots.support.appending(path: $0) }.filter { !$0.hasDirectoryPath }
        #expect(written.contains { $0.lastPathComponent == "promotions.json" })
        #expect(written.contains { $0.lastPathComponent == "notices.json" })
        var texts = written.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        texts.append(String(decoding: try LiveState.encoder().encode(digest), as: UTF8.self))
        for text in texts {
            #expect(!text.contains("made-up"))
            #expect(!text.contains("tengu"))
        }
    }

    /// The forecast must skip the offer's days whatever became of its
    /// notice, and long after the agent's record forgot the offer.
    @Test("dismiss, restart, offer over: its days are still skipped")
    func daysOutliveTheNotice() async throws {
        let rig = try Rig(record: signedInOnly())
        defer { rig.teardown() }
        let now = Date()
        let offer = Promotion(
            label: "Up to 2x", startsAt: now.addingTimeInterval(-20 * 86400),
            endsAt: now.addingTimeInterval(-6 * 86400))
        // Six weeks sampled every two hours.
        let samples = (0..<504).map { step in
            UsageSample(t: now.addingTimeInterval(Double(step - 504) * 7200), percents: [Self.weekly: step % 84])
        }
        try FileManager.default.createDirectory(at: rig.support, withIntermediateDirectories: true)
        try JSONEncoder().encode(samples).write(to: rig.support.appending(path: "history.json"))

        rig.start()
        let during = now.addingTimeInterval(-10 * 86400)
        rig.look([offer], writtenAt: during, at: during)
        rig.engine.services.notices.mutate { $0.dismissAll(at: during) }
        #expect(rig.pending.isEmpty)
        // Not even the notices file is needed.
        rig.engine.shutdown()
        let ledger = rig.engine.services.notices.ledger.fileURL
        #expect(rig.engine.services.notices.notices.count == 1)
        try? FileManager.default.removeItem(at: ledger)
        #expect(!FileManager.default.fileExists(atPath: ledger.path))

        rig.start()
        #expect(rig.engine.runningPromotions().isEmpty)
        #expect(await eventually { rig.engine.weeklyProfile != nil })
        let watched = try #require(rig.engine.weeklyProfile).historySpan
        #expect(abs(watched - (42 - 14) * 86400) < 86400, "\(watched / 86400) days")
    }

    @Test("away for a week: the row hides, the notice is neither taken back nor repeated")
    func staleThenFresh() throws {
        let rig = try Rig(record: signedInOnly())
        defer { rig.teardown() }
        rig.start()
        let start = Date().addingTimeInterval(-86400)
        let offer = Promotion(label: "Up to 2x", startsAt: start, endsAt: start.addingTimeInterval(14 * 86400))
        let left = start.addingTimeInterval(86400), back = left.addingTimeInterval(7 * 86400)
        rig.look([offer], writtenAt: left, at: left)
        let row = rig.pending
        #expect(row.count == 1)

        rig.look([offer], writtenAt: left, at: left.addingTimeInterval(4 * 86400))
        #expect(rig.engine.promotions.isEmpty)
        #expect(rig.pending == row)

        rig.look([offer], writtenAt: back, at: back)
        #expect(rig.engine.promotions == [offer])
        #expect(rig.pending == row)

        // The same trip after a dismissal: still said once.
        rig.engine.services.notices.mutate { $0.dismissAll(at: back) }
        rig.look([offer], writtenAt: back, at: back.addingTimeInterval(4 * 86400))
        rig.look([offer], writtenAt: back.addingTimeInterval(4 * 86400), at: back.addingTimeInterval(4 * 86400))
        #expect(rig.pending.isEmpty)
        #expect(rig.engine.services.notices.notices.count == 1)
    }

    @Test("an offer pulled early ends at a recent record that misses it, never at an old one")
    func pulledEarly() throws {
        let rig = try Rig(record: signedInOnly())
        defer { rig.teardown() }
        rig.start()
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 5 * 86400).rounded())
        let day = { (count: Double) in start.addingTimeInterval(count * 86400) }
        let offer = Promotion(label: "Up to 2x", startsAt: start, endsAt: day(14))
        let ends = { PromotionDates(directory: rig.support).spans.map(\.end) }
        rig.look([offer], writtenAt: day(1), at: day(1))
        #expect(ends() == [day(14)])

        // Read four days after it was written: too old to say it is over.
        rig.look([], writtenAt: day(2), at: day(6))
        #expect(ends() == [day(14)])
        #expect(rig.pending.count == 1)

        rig.look([], writtenAt: day(3), at: day(4))
        #expect(ends() == [day(3)])
        #expect(rig.engine.promotions.isEmpty && rig.pending.isEmpty)

        // Back again: its days count as the offer's, and it isn't news twice.
        rig.look([offer], writtenAt: day(5), at: day(5))
        #expect(ends() == [day(14)])
        #expect(rig.engine.promotions == [offer] && rig.pending.isEmpty)
    }

    @Test("a record written before the account changed isn't this account's")
    func switchedAccount() throws {
        let rig = try Rig(record: signedInOnly())
        defer { rig.teardown() }
        rig.start()
        let now = Date()
        let offer = Promotion(
            label: "Up to 2x", startsAt: now.addingTimeInterval(-86400), endsAt: now.addingTimeInterval(86400 * 9))
        let identity = AccountIdentity(accountUuid: "u2", organizationUuid: "o")
        let epochs = ["u1", "u2"].map {
            AccountEpoch(
                account: AccountIdentity(accountUuid: $0, organizationUuid: "o"),
                firstObservedAt: now.addingTimeInterval($0 == "u1" ? -90000 : -60), lastObservedAt: now)
        }
        for (written, count) in [(now.addingTimeInterval(-600), 0), (now, 1)] {
            _ = rig.engine.notePromotions(
                AccountRecord(
                    identity: identity, promotions: PromotionReading(promotions: [offer], writtenAt: written)),
                epochs: epochs, now: now)
            #expect(rig.engine.promotions.count == count)
            #expect(rig.engine.promotionDates.spans.count == count)
        }
        // Signed out: nothing is anyone's.
        _ = rig.engine.notePromotions(
            AccountRecord(identity: nil, promotions: PromotionReading(promotions: [offer], writtenAt: now)),
            epochs: epochs, now: now)
        #expect(rig.engine.promotions.isEmpty)
    }
}
