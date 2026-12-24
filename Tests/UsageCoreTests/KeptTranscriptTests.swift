import Foundation
import Testing

@testable import UsageCore

/// Claude Code deletes old transcripts; the totals keep what they counted
/// (docs/MEASUREMENT.md "Kept history").
@Suite("Kept history: Claude")
struct KeptTranscriptTests {
    static let now = FlexibleISO8601.date(from: "2026-08-20T00:00:00.000Z")!

    static func scanner(_ fixture: KeptFixture) -> TranscriptScanner {
        TranscriptScanner(
            root: fixture.root, cacheDirectory: fixture.storage, calendar: KeptFixture.utc)
    }

    /// Call `n` states its own size and day, so a call counted twice or
    /// not at all can't cancel out.
    static func call(_ n: Int, sidechain: Bool = false) -> String {
        """
        {"type":"assistant","isSidechain":\(sidechain),"timestamp":"2026-08-\(String(format: "%02d", 1 + n % 9))T10:\(String(format: "%02d", n % 60)):00.000Z","requestId":"r\(n)","message":{"id":"m\(n)","model":"claude-opus-\(4 + n % 2)","usage":{"input_tokens":\(1000 + n),"output_tokens":\(10 + n),"cache_creation_input_tokens":\(20 + n),"cache_read_input_tokens":\(30 + n),"cache_creation":{"ephemeral_1h_input_tokens":\(5 + n)}}}}
        """
    }

    static func calls(_ range: ClosedRange<Int>) -> [String] { range.map { call($0) } }

    static let secrets = [
        #"{"type":"user","uuid":"u1","timestamp":"2026-08-01T09:00:00.000Z","cwd":"/Users/x/SECRET-FOLDER","gitBranch":"SECRET-BRANCH","message":{"content":"SECRET-PROMPT please"}}"#,
        #"{"type":"ai-title","aiTitle":"SECRET-TITLE"}"#,
    ]

    private func scan(_ fixture: KeptFixture, now: Date = now) -> TranscriptScan {
        Self.scanner(fixture).scan(now: now)
    }

    @Test("a deleted transcript leaves the list and stays in every total")
    func deletion() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/a.jsonl", Self.secrets + Self.calls(1...12))
        try fixture.write("p/a/subagents/agent-1.jsonl", Self.calls(13...15))
        try fixture.write("p/b.jsonl", Self.calls(20...22))
        let before = scan(fixture)
        #expect(before.sessions.count == 2)
        #expect(before.daily.reduce(0) { $0 + $1.messages } == 18)

        try fixture.delete("p/a.jsonl")
        try fixture.delete("p/a")
        let after = scan(fixture)
        #expect(Totals(after) == Totals(before))
        #expect(after.sessions.map(\.id) == ["b"])

        // Again: the same answer, and the history isn't written.
        let stored = try fixture.stored(cache: false)
        #expect(scan(fixture) == after)
        #expect(try fixture.stored(cache: false) == stored)
        #expect(Self.scanner(fixture).cachedScan(now: Self.now)?.scan == after)
    }

    @Test("nothing but numbers and hashes outlives the transcript")
    func privacy() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("SECRET-PROJECT/a.jsonl", Self.secrets + Self.calls(1...3))
        _ = scan(fixture)
        #expect(try fixture.storedText().contains("SECRET-TITLE"))
        try fixture.delete("SECRET-PROJECT")
        #expect(scan(fixture).daily.count == 3)
        #expect(try !fixture.storedText().contains("SECRET"))
        #expect(try !fixture.storedText().contains("a.jsonl"))
        let mode = try FileManager.default
            .attributesOfItem(atPath: fixture.store.daysURL.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("a renamed project folder is the same transcript, seen at once or a scan later")
    func moved() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("old/a.jsonl", Self.calls(1...5))
        try fixture.write("old/a/subagents/agent-1.jsonl", Self.calls(6...7))
        let before = scan(fixture)
        try fixture.move("old", to: "new")
        #expect(scan(fixture) == before)
        #expect(fixture.store.open(now: Self.now).history.records.isEmpty)

        let elsewhere = fixture.aside.appending(path: "new")
        try FileManager.default.moveItem(at: fixture.root.appending(path: "new"), to: elsewhere)
        #expect(Totals(scan(fixture)) == Totals(before))
        try FileManager.default.moveItem(at: elsewhere, to: fixture.root.appending(path: "again"))
        #expect(scan(fixture) == before)
        #expect(fixture.store.open(now: Self.now).history.records.isEmpty)
    }

    @Test("a copy restored from an older backup counts once, with what it lacks, days and minutes")
    func olderBackup() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/a.jsonl", Self.calls(1...12))
        let before = Totals(scan(fixture))
        try fixture.delete("p/a.jsonl")
        #expect(Totals(scan(fixture)) == before)
        // The backup stops at call 7, and minutes 1–7 are live again.
        try fixture.write("p/a.jsonl", Self.calls(1...7))
        let restored = scan(fixture)
        #expect(Totals(restored) == before)
        #expect(restored.sessions.first?.apiCalls == 7)
        #expect(Totals(scan(fixture)) == before)
        // …and is then worked in again: only the new calls add.
        try fixture.write("p/a.jsonl", Self.calls(1...7) + Self.calls(40...41))
        #expect(scan(fixture).daily.reduce(0) { $0 + $1.messages } == 14)
        try fixture.delete("p/a.jsonl")
        #expect(scan(fixture).daily.reduce(0) { $0 + $1.messages } == 14)
    }

    @Test("an older copy put back over a live transcript loses nothing")
    func restoredOverLive() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/a.jsonl", Self.calls(1...12))
        let before = Totals(scan(fixture))
        try fixture.write("p/a.jsonl", Self.calls(1...4))
        #expect(Totals(scan(fixture)) == before)
        #expect(Totals(scan(fixture)) == before)
    }

    @Test("a copy made while no scan ran is recognised when its source is gone")
    func copiedThenDeletedBetweenScans() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/m.jsonl", Self.calls(1...5))
        _ = scan(fixture)
        // One name sorts before the source, one after: rank must not matter.
        for copy in ["c", "z"] {
            try fixture.write("p/\(copy).jsonl", Self.calls(1...5) + [Self.call(copy == "c" ? 10 : 11)])
        }
        try fixture.delete("p/m.jsonl")
        let after = scan(fixture)
        #expect(after.daily.reduce(0) { $0 + $1.messages } == 7)
        #expect(after.timeline.count == 7)
        #expect(Totals(scan(fixture)) == Totals(after))
    }

    @Test("deletes, restores, moves and lost caches in any order never move a total",
          arguments: 1...12)
    func anyOrder(seed: UInt64) throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        // Forks of forks, a subagent echo, and calls only one file holds.
        let files: [String: [String]] = [
            "b": Self.calls(1...6),
            "a": Self.calls(1...4) + Self.calls(10...12),
            "c": Self.calls(3...6) + Self.calls(10...10) + Self.calls(20...22),
            "b/subagents/agent-1": (4...6).map { Self.call($0, sidechain: true) } + Self.calls(30...31),
        ]
        var place: [String: String] = [:]
        for (name, lines) in files {
            place[name] = "p/\(name).jsonl"
            try fixture.write("p/\(name).jsonl", lines)
        }
        let before = Totals(scan(fixture))
        #expect(before.daily.reduce(0) { $0 + $1.messages } == 14)

        var random = SeededGenerator(state: seed)
        var steps: [String] = []
        for step in 0..<14 {
            let name = files.keys.sorted().randomElement(using: &random)!
            if let path = place[name] {
                if Bool.random(using: &random) {
                    try fixture.delete(path)
                    place[name] = nil
                    steps.append("delete \(name)")
                } else {
                    let target = "p\(step)/\(name).jsonl"
                    try fixture.move(path, to: target)
                    place[name] = target
                    steps.append("move \(name)")
                }
            } else {
                let target = "p\(step)/\(name).jsonl"
                try fixture.write(target, files[name]!)
                place[name] = target
                steps.append("restore \(name)")
            }
            if Int.random(in: 0..<3, using: &random) > 0 {
                #expect(Totals(scan(fixture)) == before, "seed \(seed): \(steps)")
                if Int.random(in: 0..<4, using: &random) == 0 {
                    try fixture.corruptCache()
                    steps.append("lose the cache")
                }
                #expect(Totals(scan(fixture)) == before, "seed \(seed), again: \(steps)")
            }
        }
    }

    @Test("the history outlives its cache", arguments: ["not json", #"{"version":5,"files":{}}"#])
    func cacheThrownAway(replacement: String) throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/a.jsonl", Self.calls(1...5))
        try fixture.write("p/b.jsonl", Self.calls(3...8))
        let before = Totals(scan(fixture))
        try fixture.delete("p/a.jsonl")
        #expect(Totals(scan(fixture)) == before)
        try Data(replacement.utf8).write(to: fixture.store.cacheURL)
        #expect(Self.scanner(fixture).cachedScan(now: Self.now) == nil)
        #expect(Totals(scan(fixture)) == before)
    }

    @Test("a root that is missing or unreadable is not a deletion")
    func rootAway() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        let now = Date()
        try fixture.write("p/a.jsonl", Self.secrets + Self.calls(1...5))
        let before = scan(fixture, now: now)
        let stored = try fixture.stored()

        chmod(fixture.root.path, 0)
        #expect(scan(fixture, now: now) == before)
        chmod(fixture.root.path, 0o755)
        let away = fixture.aside.appending(path: "agent")
        try FileManager.default.moveItem(at: fixture.root, to: away)
        #expect(scan(fixture, now: now) == before)
        #expect(scan(fixture, now: now.addingTimeInterval(29 * 86400)).sessions.count == 1)
        #expect(try fixture.stored() == stored)

        // Gone for a month: deleted, so the words go and the numbers stay.
        let later = now.addingTimeInterval(31 * 86400)
        let after = scan(fixture, now: later)
        #expect(after.daily == before.daily)
        #expect(after.sessions.isEmpty)
        #expect(try !fixture.storedText().contains("SECRET"))
        // And even that was reversible.
        try FileManager.default.moveItem(at: away, to: fixture.root)
        #expect(scan(fixture, now: now) == before)
    }

    @Test("a folder or file that can't be read keeps what it had")
    func unreadableParts() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/a.jsonl", Self.calls(1...5))
        try fixture.write("q/b.jsonl", Self.calls(6...9))
        let before = scan(fixture)
        let folder = fixture.root.appending(path: "q").path
        chmod(folder, 0)
        #expect(scan(fixture) == before)
        #expect(scan(fixture) == before)
        chmod(folder, 0o755)
        #expect(fixture.store.open(now: Self.now).history.records.isEmpty)

        // Grown, and unreadable just then: never saved as an empty file.
        try fixture.write("p/a.jsonl", Self.calls(1...5) + [Self.call(50)])
        let file = fixture.root.appending(path: "p/a.jsonl").path
        chmod(file, 0)
        #expect(scan(fixture) == before)
        chmod(file, 0o644)
        #expect(scan(fixture).daily.reduce(0) { $0 + $1.messages } == 10)
    }

    @Test("a loser of a shared call that can't be read again still counts once")
    func unreadableBetweenPasses() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/m.jsonl", Self.calls(1...5))
        let before = Totals(scan(fixture))
        // The new copy sorts first and would take the calls over.
        try fixture.write("p/a.jsonl", Self.calls(1...5))
        chmod(fixture.root.appending(path: "p/m.jsonl").path, 0)
        #expect(Totals(scan(fixture)) == before)
        #expect(Totals(scan(fixture)) == before)
        chmod(fixture.root.appending(path: "p/m.jsonl").path, 0o644)
        #expect(Totals(scan(fixture)) == before)
        #expect(Totals(scan(fixture)) == before)
    }

    @Test("a history that can't be saved is tried again, and nothing is lost meanwhile")
    func saveFails() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/a.jsonl", Self.calls(1...5))
        try fixture.write("p/b.jsonl", Self.calls(6...7))
        let before = Totals(scan(fixture))
        try fixture.delete("p/a.jsonl")
        chmod(fixture.storage.path, 0o555)
        #expect(Totals(scan(fixture)) == before)
        #expect(Totals(scan(fixture)) == before)
        chmod(fixture.storage.path, 0o755)
        #expect(fixture.store.open(now: Self.now).history.records.isEmpty)
        #expect(Totals(scan(fixture)) == before)
        #expect(fixture.store.open(now: Self.now).history.records.count == 1)
    }

    @Test("a read-only scan gives the same totals and leaves the storage byte for byte")
    func readOnly() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/a.jsonl", Self.calls(1...5))
        try fixture.write("p/b.jsonl", Self.calls(6...7))
        try fixture.write("p/c.jsonl", Self.calls(8...9))
        let before = Totals(scan(fixture))
        try fixture.delete("p/a.jsonl")
        _ = scan(fixture)
        try fixture.delete("p/b.jsonl")
        let stored = try fixture.stored()
        // Two months on, so expired rows are there to be left alone too.
        for now in [Self.now, Self.now.addingTimeInterval(60 * 86400)] {
            let scan = Self.scanner(fixture).scan(now: now, persistCache: false)
            #expect(scan.daily == before.daily)
            #expect(scan.sessions.map(\.id) == ["c"])
        }
        #expect(try fixture.stored() == stored)
    }

    @Test("a cache written before this shipped, its transcript already deleted, loses nothing")
    func upgrade() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        let gone = fixture.root.appending(path: "p/old.jsonl").path
        // As 0.103 writes it, word for word (one call, its hash and rank).
        let cache = """
            {"version":6,"files":{"\(gone)":{"mtime":800000000.5,"size":321,"excluded":0,"slotsFrom":800000000,\
            "calls":"\(TranscriptScanner.encodeCalls([.init(hash: 7, tokens: 160, sidechain: false)]))",\
            "session":{"title":"SECRET-TITLE","firstPrompt":"SECRET-PROMPT","cwd":"/SECRET","stretches":[],"prompts":1,"toolCalls":0,"compactions":0},\
            "days":{"2026-08-01":{"tokens":160,"messages":1,"models":{"claude-opus-5":{"input":100,"output":10,"cacheCreation":20,"cacheRead":30,"cacheCreation1h":5}}}},\
            "slots":[{"t":807271200,"model":"claude-opus-5","tally":{"input":100,"output":10,"cacheCreation":20,"cacheRead":30,"cacheCreation1h":5}}]}}}
            """
        try Data(cache.utf8).write(to: fixture.store.cacheURL)
        let before = try #require(Self.scanner(fixture).cachedScan(now: Self.now)).scan
        #expect(before.daily.first?.tokens == 160 && before.timeline.count == 1)
        for _ in 0..<2 { #expect(Totals(scan(fixture)) == Totals(before)) }
        #expect(try !fixture.storedText().contains("SECRET"))
    }

    // MARK: - Minutes

    @Test("a kept minute counts at 55 days and is in no file at 57, on a quiet account")
    func minutesExpire() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        let call = FlexibleISO8601.date(from: "2026-08-02T10:01:00.000Z")!
        func day(_ days: Double) -> Date { call.addingTimeInterval(days * 86400) }
        try fixture.write("p/a.jsonl", [Self.call(1)])
        let before = scan(fixture, now: day(30))
        try fixture.delete("p/a.jsonl")
        #expect(Totals(scan(fixture, now: day(30))) == Totals(before))
        // Day by day, with nothing else happening.
        for age in 31...55 { #expect(scan(fixture, now: day(Double(age))).timeline == before.timeline) }
        #expect(try fixture.storedText().contains("claude-opus-5\",1001"))

        let minute = "\(Int(call.timeIntervalSince1970 / 60))"
        #expect(try fixture.storedText().contains(minute))
        #expect(scan(fixture, now: day(56.5)).timeline.isEmpty)
        let last = scan(fixture, now: day(57))
        #expect(last.timeline.isEmpty)
        #expect(last.daily == before.daily)
        #expect(try !fixture.storedText().contains(minute))
        #expect(!FileManager.default.fileExists(atPath: fixture.store.minutesURL.path))
    }

    @Test("minutes expire while the transcripts' folder is away too")
    func minutesExpireWithoutRoot() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/a.jsonl", [Self.call(1)])
        let before = scan(fixture)
        try fixture.delete("p/a.jsonl")
        _ = scan(fixture)
        chmod(fixture.root.path, 0)
        let later = Self.now.addingTimeInterval(57 * 86400)
        #expect(Self.scanner(fixture).scan(now: later, persistCache: false).timeline.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.store.minutesURL.path))
        #expect(scan(fixture, now: later).daily == before.daily)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.minutesURL.path))
    }

    @Test("expired minutes alone cause at most one save a day")
    func expiryIsDaily() throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        // Three minutes of one morning: 10:01, 10:10 and 10:19.
        try fixture.write("p/a.jsonl", [1, 10, 19].map { Self.call($0) })
        _ = scan(fixture)
        try fixture.delete("p/a.jsonl")
        let first = FlexibleISO8601.date(from: "2026-08-02T10:01:30.000Z")!
            .addingTimeInterval(56 * 86400)
        #expect(scan(fixture, now: first).timeline.count == 2)
        let stored = try fixture.stored(cache: false)
        // The other two expire the same day: no longer counted, not yet saved.
        for hours in [1.0, 12, 13.9] {
            #expect(scan(fixture, now: first.addingTimeInterval(hours * 3600)).timeline.isEmpty)
            #expect(try fixture.stored(cache: false) == stored)
        }
        // 00:01:30, a new UTC day.
        _ = scan(fixture, now: first.addingTimeInterval(14 * 3600))
        #expect(!FileManager.default.fileExists(atPath: fixture.store.minutesURL.path))
    }

    @Test("losing the minutes costs no total", arguments: ["not json", #"{"version":99}"#, nil])
    func minutesLost(replacement: String?) throws {
        let fixture = try KeptFixture()
        defer { fixture.tearDown() }
        try fixture.write("p/a.jsonl", Self.calls(1...5))
        let before = scan(fixture)
        try fixture.delete("p/a.jsonl")
        _ = scan(fixture)
        if let replacement {
            try Data(replacement.utf8).write(to: fixture.store.minutesURL)
        } else {
            try FileManager.default.removeItem(at: fixture.store.minutesURL)
        }
        for _ in 0..<2 {
            let after = scan(fixture)
            #expect(after.daily == before.daily)
            #expect(after.timeline.isEmpty)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.store.minutesURL.path))
    }
}
