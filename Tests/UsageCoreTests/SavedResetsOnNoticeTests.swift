import Foundation
import Testing

@testable import UsageCore

/// The notice that saved resets are on: when it is there, what the faces'
/// ordinary "seen" and "dismiss" can't do to it, and that nothing is asked
/// before a face showed it. Invented accounts.
@MainActor
@Suite("Saved resets: the notice that they are on", .serialized)
struct SavedResetsOnNoticeTests {
    private let now = DigestQueryTests.iso("2027-01-10T08:00:00Z")
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private func apply(
        _ signIn: String?, _ standing: SavedResetsSwitch.Standing?, folder: String = "default",
        at date: Date? = nil, to ledger: inout NoticeLedger
    ) -> Bool {
        NoticeDetector.apply(
            savedResetsOf: signIn, standing: standing, now: date ?? now, into: &ledger, profileID: folder)
    }

    private func ids(_ ledger: NoticeLedger) -> [String] { ledger.notices.map(\.id) }

    // MARK: - The row

    @Test("one for each sign-in, in however many folders; gone when it is turned off or on by hand")
    func rows() {
        var ledger = NoticeLedger()
        #expect(apply("a", .notShown, to: &ledger))
        #expect(!apply("a", .notShown, to: &ledger) && !apply("a", .notShown, folder: "f", to: &ledger))
        #expect(apply("b", .notShown, folder: "f", to: &ledger))
        #expect(ids(ledger) == ["savedResetsOn|a", "savedResetsOn|b"])
        #expect(apply("a", .turnedOff, to: &ledger) && ids(ledger) == ["savedResetsOn|b"])
        #expect(apply("b", .on(from: now), folder: "f", to: &ledger) && ledger.notices.isEmpty)
        #expect(!apply(nil, nil, to: &ledger) && !apply("a", .on(from: nil), to: &ledger))
    }

    @Test("somebody else signs in: the one before goes, shown or not; signed out, one that was shown stays")
    func anotherSignIn() {
        var ledger = NoticeLedger()
        _ = apply("a", .notShown, to: &ledger)
        #expect(apply("b", .notShown, to: &ledger) && ids(ledger) == ["savedResetsOn|b"])
        ledger.update(id: "savedResetsOn|b") { $0.seenAt = now }
        #expect(!apply("b", .on(from: now), to: &ledger))
        #expect(!apply(nil, nil, to: &ledger) && ids(ledger) == ["savedResetsOn|b"])
        // Under the new one's name it would speak of somebody else.
        #expect(apply("c", .turnedOff, to: &ledger) && ledger.notices.isEmpty)
    }

    @Test("shown and dismissed, and then the settings are lost: it comes again, unread")
    func settingsLost() {
        var ledger = NoticeLedger()
        _ = apply("a", .notShown, to: &ledger)
        ledger.update(id: "savedResetsOn|a") { $0.seenAt = now }
        ledger.dismiss(id: "savedResetsOn|a", at: now)
        #expect(ledger.pending.isEmpty)
        #expect(!apply("a", .on(from: now), to: &ledger) && ledger.pending.isEmpty)
        #expect(apply("a", .notShown, at: now + 60, to: &ledger))
        #expect(ledger.pending.map(\.seenAt) == [nil] && ledger.pending.map(\.occurredAt) == [now + 60])
    }

    @Test("the ordinary seen, the × and Dismiss all don't touch it before it was shown")
    func ordinaryVerbs() {
        var ledger = NoticeLedger()
        _ = apply("a", .notShown, to: &ledger)
        let changes = [
            ledger.markSeen(ids: ["savedResetsOn|a"], at: now), ledger.dismiss(id: "savedResetsOn|a", at: now),
            ledger.dismissAll(at: now),
        ]
        #expect(changes == [false, false, false])
        #expect(ledger.pending.count == 1 && ledger.pending[0].seenAt == nil)
    }

    @Test("Dismiss all leaves it there once it was shown, too; its own OK takes it, and age doesn't")
    func dismissAll() {
        var ledger = NoticeLedger()
        _ = apply("a", .notShown, to: &ledger)
        ledger.update(id: "savedResetsOn|a") { $0.seenAt = now }
        ledger.record(
            Notice(id: "reset|1", kind: Notice.Kind.reset.rawValue, occurredAt: now, recordedAt: now), now: now)
        #expect(ledger.dismissAll(at: now) && ledger.pending.map(\.id) == ["savedResetsOn|a"])
        for index in 0..<(NoticeLedger.cap + 5) {
            ledger.record(
                Notice(
                    id: "reset|\(index + 2)", kind: Notice.Kind.reset.rawValue, occurredAt: now + 400 * 86400,
                    recordedAt: now),
                now: now + 400 * 86400)
        }
        #expect(ledger.pending.contains { $0.id == "savedResetsOn|a" })
        let changed = ledger.dismiss(id: "savedResetsOn|a", at: now)
        #expect(changed && !ledger.pending.contains { $0.isAboutSavedResetsOn })
    }

    // MARK: - The words

    @Test("the risk comes first, whole; the account by its private name; the dot until it was shown")
    func words() throws {
        var ledger = NoticeLedger()
        _ = apply("a", .notShown, to: &ledger)
        let card = { (names: [String: String]) in
            NoticePhrasing.card(
                pending: ledger.pending, serviceName: "Claude", accountLabels: ["default": "me@example.com"],
                privateNames: names, savedResets: ClaudeProvider().savedResets?.words, now: self.now,
                calendar: self.utc, locale: Locale(identifier: "en_US"))
        }
        let unread = card(["default": "Client work"])
        let item = try #require(unread.items.first)
        #expect(unread.indicator && item.title == "Saved resets: on, against Anthropic's rules")
        #expect(item.detail?.hasPrefix("Anthropic could limit or close the account for this.") == true)
        #expect(item.detail?.contains("The first request goes out 10 minutes after you first see this") == true)
        #expect(SavedResetsSwitch.wait == 10 * 60)
        #expect(item.account == "Client work" && item.when == "Client work · 08:00" && item.owner == "a")
        #expect(!item.dismissable && !item.seen && item.quiet == nil && item.isAboutSavedResetsOn)

        ledger.update(id: item.id) { $0.seenAt = now }
        let read = card([:])
        #expect(!read.indicator && read.items.map(\.dismissable) == [true])
        #expect(read.items[0].account == nil && read.items[0].when == "08:00")
    }

    // MARK: - Through a host

    /// Requests for saved resets, by token.
    private func count(_ fixture: MeteringHostTests.Fixture) -> Box<[String]> {
        let asked = Box<[String]>([])
        for (folder, token) in fixture.tokens {
            StubURLProtocol.register(token: token) { request in
                guard request.url?.query()?.contains("cedar_ember") == true else {
                    return (200, loadFixture("real-2026-08-07"))
                }
                asked.mutate { $0.append(folder) }
                return (200, SavedResetsRequestTests.answer([]))
            }
        }
        return asked
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date() + 10
        while Date() < deadline, !condition() { try? await Task.sleep(for: .milliseconds(25)) }
        return condition()
    }

    @Test("no request before it was shown, whatever else a face says; then ten minutes; then one; then off")
    func throughAHost() async throws {
        let fixture = try MeteringHostTests.Fixture()
        defer { fixture.tearDown() }
        let asked = count(fixture)
        try fixture.transcript(fixture.standard, id: "work-00", minutesAgo: 5)
        try fixture.transcript(fixture.personal, id: "personal-00", minutesAgo: 5)
        fixture.enroll(fixture.personal)
        let host = fixture.makeHost()
        host.start()
        defer { host.shutdown() }
        let owner = SavedResetsLedger.owner(of: "u-default|o")
        let other = SavedResetsLedger.owner(of: "u-\(fixture.personalID)|o")
        let id = Notice.savedResetsOnID(owner: owner)
        let card = { host.digest?.pendingNotices() }
        let item = { card()?.items.first { $0.id == id } }
        #expect(await eventually {
            host.engines.count == 2 && host.engines.values.allSatisfy { $0.sessionsIndexed && $0.state.snapshot != nil }
                && card()?.items.count == 2
        })
        let refresh = { (key: String) async in
            guard let engine = host.engines[key] else { return }
            await engine.askForSavedResets(after: engine.state)
        }

        host.serviceRegistry["claude"]?.notices.mutate {
            $0.record(Notice(id: "reset|1", kind: "reset", occurredAt: Date(), recordedAt: Date()))
        }
        #expect(card()?.items.count == 3)
        host.markNoticesSeen(card()?.items.map(\.id) ?? [])
        host.dismissAllNotices()
        #expect(card()?.items.count == 2)
        #expect(await host.handle(.dismissNotice(id: id)).ok == false)
        for _ in 0..<5 { await refresh("default") }
        #expect(asked.value == [] && item()?.seen == false && card()?.indicator == true)

        #expect(await host.handle(.noticesShown(ids: ["savedResetsOn|nobody"])).ok == false)
        #expect(await host.handle(.noticesShown(ids: [id])).ok)
        #expect(item()?.seen == true && item()?.dismissable == true)
        let switches = SavedResetsSwitch(fixture.defaults)
        let from = try #require(switches.standing(of: owner).from)
        #expect(abs(from.timeIntervalSinceNow - SavedResetsSwitch.wait) < 60)
        #expect(switches.standing(of: other) == .notShown)
        for _ in 0..<5 { await refresh("default") }
        #expect(asked.value == [])
        #expect(await host.handle(.dismissAllNotices).ok)
        #expect(item()?.seen == true)

        fixture.defaults.set(Date() - 1, forKey: "savedResetsFrom.\(owner)")
        for _ in 0..<3 {
            await refresh("default")
            await refresh(fixture.personalID)
        }
        #expect(asked.value == ["default"])
        #expect(host.dismissNotice(id: id) && item() == nil)

        #expect(await host.handle(.savedResetsOff(owner: "nobody")).ok == false)
        #expect(await host.handle(.savedResetsOff(owner: other)).ok)
        #expect((card()?.items ?? []).isEmpty && switches.standing(of: other) == .turnedOff)
        // Off is a person's word: a late "shown" doesn't undo it.
        #expect(await host.handle(.noticesShown(ids: [Notice.savedResetsOnID(owner: other)])).ok == false)
        #expect(switches.standing(of: other) == .turnedOff)
    }

    @Test("the notice of somebody who has signed out counts for nobody")
    func signedOut() async throws {
        let fixture = try MeteringHostTests.Fixture()
        defer { fixture.tearDown() }
        let host = fixture.makeHost()
        host.start()
        defer { host.shutdown() }
        let owner = SavedResetsLedger.owner(of: "u-default|o")
        let id = Notice.savedResetsOnID(owner: owner)
        #expect(await eventually { host.digest?.pendingNotices()?.items.contains { $0.id == id } == true })
        try Data(#"{"oauthAccount":{"accountUuid":"u-next","organizationUuid":"o","emailAddress":"n@example.com"}}"#.utf8)
            .write(to: fixture.standard.identityFileURL)
        #expect(!host.noticesShown([id], now: Date() + 60))
        #expect(SavedResetsSwitch(fixture.defaults).standing(of: owner) == .notShown)
        #expect(host.digest?.pendingNotices()?.items.map(\.owner) == [SavedResetsLedger.owner(of: "u-next|o")])
    }

    @Test("an account that isn't metered any more: nobody could answer its notice, so it goes, and comes back")
    func notMetered() async throws {
        let fixture = try MeteringHostTests.Fixture()
        defer { fixture.tearDown() }
        let host = fixture.makeHost()
        host.start()
        defer { host.shutdown() }
        let id = Notice.savedResetsOnID(owner: SavedResetsLedger.owner(of: "u-default|o"))
        let isThere = { host.digest?.pendingNotices()?.items.contains { $0.id == id } == true }
        #expect(await eventually { isThere() })
        for (enabled, isWanted) in [(false, false), (true, true)] {
            ProfileStore.save(
                ProfileStore.resolved(
                    ProfileStore.load(from: fixture.defaults), provider: ClaudeProvider(), now: now
                ).map {
                    var profile = $0
                    profile.enabled = enabled
                    return profile
                }, to: fixture.defaults)
            host.reloadProfiles()
            #expect(await eventually { isThere() == isWanted })
        }
    }
}
