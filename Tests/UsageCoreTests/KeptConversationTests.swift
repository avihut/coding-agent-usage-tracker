import Foundation
import Testing

@testable import UsageCore

/// The same promise for Antigravity, whose forks copy calls by value.
@Suite("Kept history: Antigravity")
struct KeptConversationTests {
    private let now = AntigravityFixture.midday()

    private func row(_ n: Int) -> String {
        AntigravityFixture.call(
            at: now.addingTimeInterval(Double(-n) * 7200), input: 1000 + n, cacheRead: n, output: 1 + n, step: n)
    }

    private func delete(_ id: String, _ fixture: AntigravityFixture) throws {
        try FileManager.default.removeItem(at: fixture.home.appending(path: "conversations/\(id).db"))
        try FileManager.default.removeItem(at: fixture.home.appending(path: "brain/\(id)"))
    }

    private func store(_ fixture: AntigravityFixture) -> KeptTokenHistoryStore {
        KeptTokenHistoryStore(cacheURL: fixture.cache.appending(path: "activity-cache.json"))
    }

    @Test("a deleted conversation stays in every total, and a second scan writes nothing")
    func deletion() throws {
        let fixture = try AntigravityFixture()
        defer { fixture.tearDown() }
        let id = try fixture.conversation(
            rows: [AntigravityFixture.prompt(at: now.addingTimeInterval(-60))] + (1...20).map(row))
        let source = fixture.source()
        let before = source.scanTranscripts(now: now)
        #expect(before.daily.reduce(0) { $0 + $1.prompts } == 1)
        // The CLI may leave the step log behind: the listing decides.
        try FileManager.default.removeItem(at: fixture.home.appending(path: "conversations/\(id).db"))
        #expect(source.scanTranscriptsReadOnly(now: now) == before)
        #expect(!FileManager.default.fileExists(atPath: store(fixture).daysURL.path))
        #expect(source.scanTranscripts(now: now) == before)
        let saved = try Data(contentsOf: store(fixture).daysURL)
        #expect(source.scanTranscripts(now: now) == before)
        #expect(source.cachedScan(now: now)?.scan == before)
        #expect(try Data(contentsOf: store(fixture).daysURL) == saved)
        // Restored from an older backup, then whole.
        try fixture.conversation(id, rows: (1...6).map(row))
        #expect(source.scanTranscripts(now: now) == before)
        try fixture.conversation(
            id, rows: [AntigravityFixture.prompt(at: now.addingTimeInterval(-60))] + (1...20).map(row))
        #expect(source.scanTranscripts(now: now) == before)
        #expect(store(fixture).open(now: now).history.records.isEmpty)
    }

    @Test("a conversation folder that is away is not a deletion")
    func folderAway() throws {
        let fixture = try AntigravityFixture()
        defer { fixture.tearDown() }
        try fixture.conversation(rows: (1...5).map(row))
        let before = fixture.source().scanTranscripts(now: now)
        let folder = fixture.home.appending(path: "conversations")
        chmod(folder.path, 0)
        #expect(fixture.source().scanTranscripts(now: now) == before)
        chmod(folder.path, 0o755)
        try FileManager.default.moveItem(at: folder, to: fixture.root.appending(path: "away"))
        #expect(fixture.source().scanTranscripts(now: now) == before)
        #expect(!FileManager.default.fileExists(atPath: store(fixture).daysURL.path))
    }

    @Test("a version 1 cache whose conversation is gone loses nothing")
    func upgrade() throws {
        let fixture = try AntigravityFixture()
        defer { fixture.tearDown() }
        try FileManager.default.createDirectory(at: fixture.cache, withIntermediateDirectories: true)
        let path = fixture.transcriptURL("aa-1").path
        let t = now.timeIntervalSinceReferenceDate
        try Data("""
            {"version":1,"files":{"\(path)":{"mtime":\(t),"size":9,"prompts":[{"t":\(t),"source":"USER_EXPLICIT"}],\
            "calls":[{"t":\(t),"model":"gemini-4-neon","input":5,"cacheRead":2,"output":1}]}}}
            """.utf8).write(to: store(fixture).cacheURL)
        for _ in 0..<2 {
            let day = try #require(fixture.source().scanTranscripts(now: now).daily.first)
            #expect(day.tokens == 8 && day.messages == 1 && day.prompts == 1)
        }
    }

    @Test("forks deleted and restored in any order never move a total", arguments: 1...12)
    func anyOrder(seed: UInt64) throws {
        let fixture = try AntigravityFixture()
        defer { fixture.tearDown() }
        let prompt = AntigravityFixture.prompt(at: now.addingTimeInterval(-7200))
        let files: [String: [String]] = [
            "aa-2": [prompt] + (1...6).map(row),
            "aa-1": [prompt] + (1...4).map(row) + (10...12).map(row),
            "aa-3": (3...6).map(row) + [row(10)] + (20...22).map(row),
            // Started in the same second as the others: a prompt of its own.
            "aa-4": [prompt] + (30...31).map(row),
        ]
        for (id, rows) in files { try fixture.conversation(id, rows: rows) }
        let source = fixture.source()
        let before = source.scanTranscripts(now: now)
        #expect(before.daily.reduce(0) { $0 + $1.messages } == 14)
        #expect(before.daily.reduce(0) { $0 + $1.prompts } == 2)

        var random = SeededGenerator(state: seed)
        var live = Set(files.keys)
        var steps: [String] = []
        for _ in 0..<14 {
            let id = files.keys.sorted().randomElement(using: &random)!
            if live.remove(id) != nil {
                try delete(id, fixture)
                steps.append("delete \(id)")
            } else {
                try fixture.conversation(id, rows: files[id]!)
                live.insert(id)
                steps.append("restore \(id)")
            }
            if Int.random(in: 0..<3, using: &random) > 0 {
                #expect(Totals(source.scanTranscripts(now: now)) == Totals(before), "seed \(seed): \(steps)")
                #expect(Totals(source.scanTranscripts(now: now)) == Totals(before), "again: \(steps)")
            }
        }
    }
}
