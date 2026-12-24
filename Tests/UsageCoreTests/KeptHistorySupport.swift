import Foundation
import Testing

@testable import UsageCore

/// A throwaway tree of transcripts and the app's own storage beside it, for
/// the kept-history suites of all three scanners.
struct KeptFixture {
    let base: URL
    var root: URL { base.appending(path: "agent") }
    var storage: URL { base.appending(path: "storage") }
    var aside: URL { base.appending(path: "aside") }
    var store: KeptTokenHistoryStore {
        KeptTokenHistoryStore(cacheURL: storage.appending(path: "activity-cache.json"))
    }

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appending(path: "kept-history-\(UUID().uuidString)")
        for url in [root, storage, aside] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    func tearDown() {
        chmod(root.path, 0o755)
        chmod(storage.path, 0o755)
        try? FileManager.default.removeItem(at: base)
    }

    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    func write(_ path: String, _ lines: [String]) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    func delete(_ path: String) throws {
        try FileManager.default.removeItem(at: root.appending(path: path))
    }

    func move(_ path: String, to other: String) throws {
        let target = root.appending(path: other)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: root.appending(path: path), to: target)
    }

    /// Every file of the app's storage: name → bytes and mtime. The cache is
    /// left out on request: it is saved anew by every scan.
    func stored(cache: Bool = true) throws -> [String: String] {
        var files: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: storage.path)
        where cache || name != "activity-cache.json" {
            let url = storage.appending(path: name)
            let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]
            files[name] = "\(modified ?? "")" + (try Data(contentsOf: url)).base64EncodedString()
        }
        return files
    }

    /// Everything the app has on disk, as text.
    func storedText() throws -> String {
        try FileManager.default.contentsOfDirectory(atPath: storage.path)
            .map { String(decoding: try Data(contentsOf: storage.appending(path: $0)), as: UTF8.self) }
            .joined(separator: "\n")
    }

    func corruptCache() throws {
        try Data("not json".utf8).write(to: store.cacheURL)
    }
}

/// The numbers a deletion must not move.
struct Totals: Equatable, CustomStringConvertible {
    let daily: [DailyActivity]
    let timeline: [TokenSlot]

    init(_ scan: TranscriptScan) {
        daily = scan.daily
        timeline = scan.timeline
    }

    var description: String {
        daily.map { "\($0.day.timeIntervalSince1970): \($0.messages)m \($0.prompts)p \($0.tokens)t" }
            .joined(separator: ", ") + " | \(timeline.count) slots"
    }
}

/// Deterministic, so a failing sequence can be run again.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
