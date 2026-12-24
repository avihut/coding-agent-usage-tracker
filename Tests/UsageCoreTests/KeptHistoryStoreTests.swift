import Foundation
import Testing

@testable import UsageCore

/// The file that can't be rebuilt: what a save survives.
@Suite("Kept history: storage")
struct KeptHistoryStoreTests {
    static let now = Date(timeIntervalSince1970: 1_790_000_000)

    static func record(_ tokens: Int, minutesAgo: Double = 5) -> KeptTokenHistory.Record {
        let tally = TokenTally(input: tokens, output: 1, cacheCreation: 2, cacheRead: 3, cacheCreation1h: 1)
        return KeptTokenHistory.Record(
            days: ["2026-09-21": .init(messages: 2, prompts: 1, models: ["claude-opus-5": tally])],
            slots: [TokenSlot(
                t: Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60 - minutesAgo).rounded(.down) * 60),
                model: "claude-opus-5", tally: tally)],
            counted: [1, .max], elsewhere: [7])
    }

    @discardableResult
    private func save(_ fixture: KeptFixture, now: Date = now, _ change: (inout KeptTokenHistory) -> Void) -> Bool {
        var opened = fixture.store.open(now: now)
        change(&opened.history)
        return fixture.store.save(opened, cache: Data("{}".utf8), now: now)
    }

    @Test("what is saved reads back whole")
    func roundTrip() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        var older = Self.record(9)
        older.olderRule = true
        #expect(save(fixture) { $0.records = [0xAB: Self.record(5), .max: older] })
        let read = fixture.store.open(now: Self.now).history
        #expect(read.records == [0xAB: Self.record(5), .max: older])
    }

    @Test("a save gives way when another host has saved since this scan began")
    func twoHosts() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        #expect(save(fixture) { _ in })
        var slow = fixture.store.open(now: Self.now)
        #expect(save(fixture) { $0.records[1] = Self.record(5) })
        slow.history.records[2] = Self.record(6)
        #expect(!fixture.store.save(slow, cache: Data("stale".utf8), now: Self.now))
        #expect(Set(fixture.store.open(now: Self.now).history.records.keys) == [1])
        #expect(try Data(contentsOf: fixture.store.cacheURL) == Data("{}".utf8))
        // The scan after starts from what is there, and both are kept.
        #expect(save(fixture) { $0.records[2] = Self.record(6) })
        #expect(Set(fixture.store.open(now: Self.now).history.records.keys) == [1, 2])
    }

    @Test("a damaged file falls back to the copy before it and is set aside, for a time")
    func damaged() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        save(fixture) { $0.records[1] = Self.record(5) }
        save(fixture) { $0.records[2] = Self.record(6) }
        // The copy holds no minute row.
        let previous = try String(contentsOf: fixture.store.previousURL, encoding: .utf8)
        #expect(!previous.contains("\(Int(Self.now.timeIntervalSince1970 / 60) - 5)"))

        try Data("{\"version\":1,\"fil".utf8).write(to: fixture.store.daysURL)
        #expect(Set(fixture.store.open(now: Self.now).history.records.keys) == [1])
        #expect(save(fixture) { _ in })
        #expect(Set(fixture.store.open(now: Self.now).history.records.keys) == [1])
        let exists = { FileManager.default.fileExists(atPath: fixture.store.damagedURL.path) }
        #expect(exists())
        #expect(save(fixture, now: Self.now.addingTimeInterval(55 * 86400)) { _ in })
        #expect(exists())
        #expect(save(fixture, now: Self.now.addingTimeInterval(57 * 86400)) { _ in })
        #expect(!exists())
    }

    @Test("implausible counts are damage, not an overflow")
    func implausible() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try Data(#"{"version":1,"files":{"01":{"d":{"2026-09-21":[1,0,["m",9000000000000000000,1,1,1,1]]}}}}"#.utf8)
            .write(to: fixture.store.daysURL)
        #expect(fixture.store.open(now: Self.now).history.records.isEmpty)
    }

    @Test("a newer build's file is never rewritten, and the cache waits for it")
    func newerVersion() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        let newer = Data(#"{"version":2,"files":{},"projects":[]}"#.utf8)
        try newer.write(to: fixture.store.daysURL)
        #expect(!save(fixture) { $0.records[1] = Self.record(5) })
        #expect(try Data(contentsOf: fixture.store.daysURL) == newer)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.cacheURL.path))
        // With nothing to keep, scanning goes on as ever.
        #expect(save(fixture) { _ in })
        #expect(try Data(contentsOf: fixture.store.daysURL) == newer)
    }

    @Test("a day without a midnight still has a date")
    func clocksChangeAtMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        // 2026-09-06 begins at 01:00 there.
        let noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 6, hour: 12)))
        let label = KeptTokenHistory.dayFormatter(calendar).string(from: noon)
        #expect(KeptTokenHistory.date(of: label, calendar: calendar) == calendar.startOfDay(for: noon))
    }
}
