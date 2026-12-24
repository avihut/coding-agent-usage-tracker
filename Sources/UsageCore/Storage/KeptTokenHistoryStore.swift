import Darwin
import Foundation

/// The kept history on disk, beside the activity cache it outlives:
///
/// - `token-history.json` — the days. It can't be rebuilt, so it is flushed
///   before it replaces the old one, the one before stays as
///   `token-history.previous.json`, a damaged one is set aside rather than
///   overwritten, and one from a newer build is never touched.
/// - `token-history-minutes.json` — the per-minute rows, alone in their own
///   file: no other copy ever holds them, and losing them costs no total.
///
/// SAVING IS ONE STEP WITH THE CACHE: history first, then the cache that no
/// longer mentions the gone transcripts. A history that can't be saved
/// leaves the cache as it was, and the next scan finds the same transcripts
/// gone. Only the lease holder saves, but its scan runs detached and can
/// finish after the lease has moved on, so a save also takes a lock and
/// gives way when the cache is no longer the one this scan started from.
struct KeptTokenHistoryStore: Sendable {
    let cacheURL: URL

    private var directory: URL { cacheURL.deletingLastPathComponent() }
    var daysURL: URL { directory.appending(path: "token-history.json") }
    var previousURL: URL { directory.appending(path: "token-history.previous.json") }
    var damagedURL: URL { directory.appending(path: "token-history.damaged.json") }
    var minutesURL: URL { directory.appending(path: "token-history-minutes.json") }
    private var lockURL: URL { directory.appending(path: "token-history.lock") }

    static let version = 1
    /// How long a minute row lives: the scanners' own timeline.
    static var minuteRetention: TimeInterval { TranscriptScanner.timelineRetention }
    /// Expired rows alone cause at most one save per day, told by the UTC day
    /// and not by hours since the last one: whoever starts a scan for them
    /// (`ActivityScanThrottle.isNewDay`) goes by the same day, so the scan it
    /// starts is always one that may drop them. Two rolling waits would add up.
    static func expiryDay(of date: Date) -> Double {
        (date.timeIntervalSince1970 / 86400).rounded(.down)
    }

    /// What a scan started from. `history` is the scan's to change.
    struct Opened {
        var history: KeptTokenHistory
        /// When the cache was last saved; nil when there is none.
        var lastScan: Date? { stamp?.modified }
        fileprivate let original: KeptTokenHistory
        fileprivate let state: State
        fileprivate let minutes: Minutes
        fileprivate let stamp: Stamp?
    }

    fileprivate enum State {
        case ready
        /// Unusable: rewritten from the previous copy, or from nothing.
        case damaged
        /// Written by a newer build, or unreadable right now: hands off.
        case blocked
    }

    fileprivate struct Minutes {
        var rows: [UInt64: [TokenSlot]] = [:]
        var trimmedAt = Date.distantPast
        var unusable = false
    }

    /// The cache file's identity: a save replaces the file, so another
    /// host's shows as another one.
    fileprivate struct Stamp: Equatable {
        let inode: UInt64
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            inode = UInt64(info.st_ino)
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }

        var modified: Date {
            Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1e9)
        }
    }

    // MARK: Reading

    /// Call BEFORE loading the cache: the stamp must not be newer than it.
    /// Reads only.
    func open(now: Date) -> Opened {
        let stamp = Stamp(cacheURL)
        var (history, state) = loadDays()
        let minutes = loadMinutes()
        let cutoff = now.addingTimeInterval(-Self.minuteRetention)
        for (key, rows) in minutes.rows {
            history.records[key]?.slots = rows.filter { $0.t >= cutoff }
        }
        return Opened(
            history: history, original: history, state: state, minutes: minutes, stamp: stamp)
    }

    private func loadDays() -> (KeptTokenHistory, State) {
        guard let data = try? Data(contentsOf: daysURL) else {
            return (KeptTokenHistory(), TranscriptPresence.isGone(daysURL.path) ? .ready : .blocked)
        }
        let decoder = JSONDecoder()
        if let header = try? decoder.decode(Header.self, from: data), header.version > Self.version {
            return (KeptTokenHistory(), .blocked)
        }
        if let file = try? decoder.decode(DayFile.self, from: data) { return (file.history, .ready) }
        let previous = (try? Data(contentsOf: previousURL))
            .flatMap { try? decoder.decode(DayFile.self, from: $0) }
        return (previous?.history ?? KeptTokenHistory(), .damaged)
    }

    private func loadMinutes() -> Minutes {
        guard let data = try? Data(contentsOf: minutesURL) else {
            return Minutes(unusable: !TranscriptPresence.isGone(minutesURL.path))
        }
        guard let file = try? JSONDecoder().decode(MinuteFile.self, from: data),
              file.version == Self.version
        else { return Minutes(unusable: true) }
        return Minutes(rows: file.rows, trimmedAt: Date(timeIntervalSince1970: file.trimmed))
    }

    // MARK: Saving

    /// False when nothing was saved: another host got there first, or the
    /// history couldn't be written. Either way the next scan starts over.
    @discardableResult
    func save(_ opened: Opened, cache: Data, now: Date) -> Bool {
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = BlockingFileLock(url: lockURL)
        defer { lock.unlock() }
        guard Stamp(cacheURL) == opened.stamp else { return false }

        clearLeftovers(now: now)
        if opened.state == .blocked {
            saveMinutes(opened.minutes.rows, over: opened.minutes, now: now)
            guard opened.history.records.isEmpty else { return false }
        } else {
            let days = DayFile(opened.history)
            if opened.state == .damaged || days != DayFile(opened.original) {
                guard saveDays(days, replacingDamaged: opened.state == .damaged, now: now)
                else { return false }
            }
            saveMinutes(
                opened.history.records.mapValues(\.slots).filter { !$0.value.isEmpty },
                over: opened.minutes, now: now)
        }
        // An optimization: scanning still works without it.
        return (try? cache.write(to: cacheURL, options: .atomic)) != nil
    }

    /// For an account no engine scans right now (`MeteringHost`).
    func expire(now: Date) { expire(open(now: now), now: now) }

    /// For a scan that may not judge, and so saves nothing else: what has
    /// expired still leaves the disk, however long the root stays away.
    func expire(_ opened: Opened, now: Date) {
        guard !opened.minutes.rows.isEmpty || opened.minutes.unusable || Stamp(damagedURL) != nil
        else { return }
        let lock = BlockingFileLock(url: lockURL)
        defer { lock.unlock() }
        guard Stamp(cacheURL) == opened.stamp else { return }
        clearLeftovers(now: now)
        saveMinutes(opened.minutes.rows, over: opened.minutes, now: now)
    }

    /// What a crashed save left half-written, and a damaged file whose time
    /// is up.
    private func clearLeftovers(now: Date) {
        for url in [daysURL, minutesURL] { unlink(Self.partial(url).path) }
        if let kept = Stamp(damagedURL),
           now.timeIntervalSince(kept.modified) >= Self.minuteRetention {
            unlink(damagedURL.path)
        }
    }

    private func saveDays(_ days: DayFile, replacingDamaged damaged: Bool, now: Date) -> Bool {
        guard let data = Self.encoded(days), Self.writeFlushed(data, to: Self.partial(daysURL))
        else { return false }
        if damaged {
            if rename(daysURL.path, damagedURL.path) == 0 {
                try? FileManager.default.setAttributes(
                    [.modificationDate: now], ofItemAtPath: damagedURL.path)
            }
        } else {
            unlink(previousURL.path)
            link(daysURL.path, previousURL.path)
        }
        return rename(Self.partial(daysURL).path, daysURL.path) == 0
    }

    /// Best effort: the days never wait for these. Every save drops the
    /// expired rows; with nothing else to change, they alone are reason
    /// enough once a day.
    private func saveMinutes(_ rows: [UInt64: [TokenSlot]], over old: Minutes, now: Date) {
        let cutoff = now.addingTimeInterval(-Self.minuteRetention)
        func current(_ rows: [UInt64: [TokenSlot]]) -> [UInt64: [TokenSlot]] {
            rows.mapValues { $0.filter { $0.t >= cutoff } }.filter { !$0.value.isEmpty }
        }
        let kept = current(rows)
        let expired = old.rows.values.contains { $0.contains { $0.t < cutoff } }
        let rested = Self.expiryDay(of: now) != Self.expiryDay(of: old.trimmedAt)
        guard old.unusable || kept != current(old.rows) || (expired && rested) else { return }
        guard !kept.isEmpty else {
            unlink(minutesURL.path)
            return
        }
        let file = MinuteFile(rows: kept, trimmed: now)
        if let data = Self.encoded(file), Self.writeFlushed(data, to: Self.partial(minutesURL)) {
            rename(Self.partial(minutesURL).path, minutesURL.path)
        }
    }

    private static func partial(_ url: URL) -> URL { url.appendingPathExtension("partial") }

    private static func encoded(_ value: some Encodable) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(value)
    }

    private static func writeFlushed(_ data: Data, to url: URL) -> Bool {
        let fd = Darwin.open(url.path, O_CREAT | O_TRUNC | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            return true
        } catch {
            unlink(url.path)
            return false
        }
    }
}

extension KeptTokenHistoryStore {
    /// An account's own storage directory, where every scanner's cache is.
    init(directory: URL) { self.init(cacheURL: directory.appending(path: "activity-cache.json")) }
}

// MARK: - File formats

/// Compact on purpose — a record is about 110 bytes. A field added here
/// raises `KeptTokenHistoryStore.version`: an older build then leaves the
/// file alone instead of rewriting it without the field.
private struct Header: Decodable {
    let version: Int

    enum CodingKeys: String, CodingKey { case version }
}

private struct DayFile: Codable, Equatable {
    var version = KeptTokenHistoryStore.version
    var files: [String: Entry]

    enum CodingKeys: String, CodingKey { case version, files }

    struct Entry: Codable, Equatable {
        var days: [String: Row]
        var counted: String?
        var elsewhere: String?
        var olderRule: Bool?

        enum CodingKeys: String, CodingKey {
            case days = "d"
            case counted = "c"
            case elsewhere = "e"
            case olderRule = "o"
        }
    }

    /// `[messages, prompts, [model, …five token kinds], …]`
    struct Row: Codable, Equatable {
        var day: KeptTokenHistory.Day

        init(_ day: KeptTokenHistory.Day) { self.day = day }

        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            day = KeptTokenHistory.Day(messages: try row.count(), prompts: try row.count())
            while !row.isAtEnd {
                var model = try row.nestedUnkeyedContainer()
                day.models[try model.decode(String.self)] = try model.tally()
            }
        }

        func encode(to encoder: Encoder) throws {
            var row = encoder.unkeyedContainer()
            try row.encode(day.messages)
            try row.encode(day.prompts)
            for (name, tally) in day.models.sorted(by: { $0.key < $1.key }) {
                var model = row.nestedUnkeyedContainer()
                try model.encode(name)
                try model.encode(tally)
            }
        }
    }

    init(_ history: KeptTokenHistory) {
        files = Dictionary(uniqueKeysWithValues: history.records.map { key, record in
            (Hex.string(key), Entry(
                days: record.days.mapValues(Row.init),
                counted: record.counted.isEmpty ? nil : Hex.string(record.counted),
                elsewhere: record.elsewhere.isEmpty ? nil : Hex.string(record.elsewhere),
                olderRule: record.olderRule ? true : nil))
        })
    }

    var history: KeptTokenHistory {
        var history = KeptTokenHistory()
        for (name, entry) in files {
            guard let key = UInt64(name, radix: 16) else { continue }
            history.records[key] = KeptTokenHistory.Record(
                days: entry.days.mapValues(\.day),
                counted: Hex.set(entry.counted), elsewhere: Hex.set(entry.elsewhere),
                olderRule: entry.olderRule ?? false)
        }
        return history
    }
}

private struct MinuteFile: Codable {
    var version = KeptTokenHistoryStore.version
    /// When expired rows were last dropped, epoch seconds.
    var trimmed: Double
    var files: [String: [Row]]

    enum CodingKeys: String, CodingKey { case version, trimmed, files }

    /// `[minutes since 1970, model, …five token kinds]`
    struct Row: Codable {
        var slot: TokenSlot

        init(_ slot: TokenSlot) { self.slot = slot }

        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            let minute = try row.count()
            slot = TokenSlot(
                t: Date(timeIntervalSince1970: Double(minute) * 60),
                model: try row.decode(String.self), tally: try row.tally())
        }

        func encode(to encoder: Encoder) throws {
            var row = encoder.unkeyedContainer()
            try row.encode(Int(slot.t.timeIntervalSince1970 / 60))
            try row.encode(slot.model)
            try row.encode(slot.tally)
        }
    }

    init(rows: [UInt64: [TokenSlot]], trimmed: Date) {
        self.trimmed = trimmed.timeIntervalSince1970
        files = Dictionary(uniqueKeysWithValues: rows.map { (Hex.string($0.key), $0.value.map(Row.init)) })
    }

    var rows: [UInt64: [TokenSlot]] {
        var rows: [UInt64: [TokenSlot]] = [:]
        for (name, slots) in files {
            if let key = UInt64(name, radix: 16) { rows[key] = slots.map(\.slot) }
        }
        return rows
    }
}

private enum Hex {
    static func string(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }

    static func string(_ values: Set<UInt64>) -> String { values.sorted().map(string).joined() }

    static func set(_ text: String?) -> Set<UInt64> {
        let digits = Array((text ?? "").utf8)
        return Set(stride(from: 0, to: digits.count - digits.count % 16, by: 16).compactMap {
            UInt64(String(decoding: digits[$0..<$0 + 16], as: UTF8.self), radix: 16)
        })
    }
}

extension UnkeyedDecodingContainer {
    /// A plausible count. Anything else is damage, and summing it could
    /// overflow.
    fileprivate mutating func count() throws -> Int {
        let value = try decode(Int.self)
        guard (0...1_000_000_000_000_000).contains(value) else {
            throw DecodingError.dataCorruptedError(in: self, debugDescription: "implausible count")
        }
        return value
    }

    fileprivate mutating func tally() throws -> TokenTally {
        TokenTally(
            input: try count(), output: try count(), cacheCreation: try count(),
            cacheRead: try count(), cacheCreation1h: try count())
    }
}

extension UnkeyedEncodingContainer {
    fileprivate mutating func encode(_ tally: TokenTally) throws {
        for value in [
            tally.input, tally.output, tally.cacheCreation, tally.cacheRead, tally.cacheCreation1h,
        ] { try encode(value) }
    }
}
