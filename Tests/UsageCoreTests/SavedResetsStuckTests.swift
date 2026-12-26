import Foundation
import Testing

@testable import UsageCore

/// An account whose sign-in ran out while nobody used it: from the network
/// through the engine and the digest as a file to the line in the Alerts card.
@MainActor
@Suite("Saved resets: a list that can't be renewed", .serialized)
struct SavedResetsStuckTests {
    @Test("one 401 is nothing; two hours of them and the card stops promising; the next good answer brings it back")
    func chain() async throws {
        let rig = try SavedResetsEngineTests.Rig()
        defer { rig.teardown() }
        rig.answer.value = (200, SavedResetsRequestTests.answer(
            [SavedResetsRequestTests.grant(["seven_day"], left: 1, ends: "2099-02-03T03:30:00Z")]))
        // After the switch is turned on, below.
        let start = Date() + 60
        rig.now.value = start
        try await rig.start(allowed: SavedResetsEngineTests.Rig.signIn)
        await rig.follow()

        /// One ordinary refresh, answered with `status`, and the card's line after it.
        func line(after hours: Double, _ status: Int) async throws -> String {
            let now = start + hours * 3600
            rig.now.value = now
            rig.ordinary.value = status
            let before = rig.ordinaryAsked
            rig.engine.refresh(.activity, now: now)
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline, rig.ordinaryAsked == before || rig.engine.savedResetsTurn != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(rig.ordinaryAsked > before)
            let file = try LiveState.encoder().encode(#require(rig.published.value))
            let list = try LiveState.decoder().decode(LiveState.self, from: file).engine.savedResets
            #expect(list?.stateValue == .known && list?.groups.count == 1)
            return AlertsPhrasing.lines(
                for: [ResetWatch(
                    name: nil, isOn: true, list: list, now: now, calendar: ResetWorld.calendar("UTC"),
                    locale: ResetWorld.locale)],
                announcer: "Anthropic", app: "Agent Usage", isSending: true)[0].text
        }

        let promise = "You hear of each new reset"
        #expect(try await line(after: 1.5, 401).hasPrefix(promise))
        #expect(try await line(after: 2.5, 401).hasPrefix(promise))
        let stuck = try await line(after: 3.6, 401)
        #expect(stuck.hasPrefix("Saved resets haven't been checked since "))
        #expect(stuck.hasSuffix(". The sign-in ran out. Open Claude Code to renew it."
            + " Until that changes, you may not hear of a new one."))
        // The refused ones were the ordinary requests.
        #expect(rig.resetsAsked == 1)
        #expect(try await line(after: 4, 200).hasPrefix(promise))
        #expect(rig.resetsAsked == 2)
    }
}
