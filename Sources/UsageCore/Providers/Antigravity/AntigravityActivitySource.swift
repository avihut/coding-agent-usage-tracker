import Foundation

// MARK: - Local activity

/// Antigravity CLI's on-disk traces: one `transcript.jsonl` per
/// conversation, under `brain/<id>/.system_generated/logs/`, one JSON row
/// per conversation step. Model-call rows carry the model (with its effort
/// suffix) and the call's own token counts — uncached input, cache read,
/// and output including thinking — which match the CLI's SQLite store call
/// for call (docs/plans/antigravity.md).
///
/// Strictly read-only (spec §10). Three rules keep it that way:
/// - Conversations are found by LISTING `conversations/` by name. The
///   `.db` files there are WAL-mode SQLite, and opening one that has no
///   `-shm` beside it creates one inside the agent home — so none is ever
///   opened.
/// - `brain/` is never walked: it also holds tool outputs, scratch space
///   and git worktrees. Each transcript path is built from a listed id.
/// - Only the timestamp, step type and source, step index, model and the
///   three token counts are decoded; message text, thinking and tool
///   arguments never become a value.
public struct AntigravityActivitySource: LocalActivitySource {
    let tree: AntigravityHome
    private let cacheURL: URL
    private let calendar: Calendar

    public init(home: URL, cacheDirectory: URL, calendar: Calendar = .current) {
        self.tree = AntigravityHome(root: home)
        self.cacheURL = cacheDirectory.appending(path: "activity-cache.json")
        self.calendar = calendar
    }

    /// The flat conversation folder: one file per conversation (and its
    /// `-wal` moving while one is live) — presence, FSEvents and the mtime
    /// probe all read it. Never `brain/`, whose step outputs and worktrees
    /// would swamp the probe.
    public var watchDirectories: [URL] { [tree.conversationsDirectory] }
    /// The newest conversation write, uncapped — not the shared capped
    /// mtime walk, which could miss the active conversation in a folder of
    /// thousands and so starve the quota probe, whose schedule reads this.
    public func lastActivity(now: Date) -> Date? { tree.newestConversationWrite() }
    public var displayPath: String { "~/.gemini/antigravity-cli" }
    public var displayPaths: [String] {
        [
            "~/.gemini/antigravity-cli/conversations (file names only)",
            "~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl",
        ]
    }

    public func scanTranscripts(now: Date) -> TranscriptScan {
        scan(now: now, persistCache: true)
    }

    public func scanTranscriptsReadOnly(now: Date) -> TranscriptScan {
        scan(now: now, persistCache: false)
    }

    /// Prompts ride the transcript scan (`USER_INPUT` rows).
    public func scanPromptDays() -> [Date: Int] { [:] }

    /// Nil on purpose: there is no retention setting to project, and a
    /// measure would have to walk `brain/` — worktrees and all.
    public func diskUsage(now: Date) -> TranscriptDiskUsage? { nil }

    // MARK: Scan

    private func scan(now: Date, persistCache: Bool) -> TranscriptScan {
        let store = KeptTokenHistoryStore(cacheURL: cacheURL)
        // Before the cache: a save gives way to one made after this point.
        var opened = store.open(now: now)
        let known = savedCache()?.files ?? [:]
        var files: [String: AntigravityTranscript.Record] = [:]
        /// Records whose conversation no longer states them: deleted, or put
        /// back as an older copy.
        var gone: [String: AntigravityTranscript.Record] = [:]
        for id in tree.conversationIDs() {
            let url = tree.transcriptURL(for: id)
            let path = url.path
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            else { continue }
            let mtime = attributes[.modificationDate] as? Date ?? .distantPast
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            if let record = known[path], record.mtime == mtime, record.size == size {
                files[path] = record
                continue
            }
            // A read that fails leaves the old record (or none) in place: it
            // must not be cached as an empty file under today's stamp, or a
            // finished conversation — which never changes again — would
            // lose its calls for good.
            guard let record = AntigravityTranscript.parse(url: url, mtime: mtime, size: size)
            else {
                files[path] = known[path]
                continue
            }
            files[path] = record
            if let held = known[path], record.calls.count < held.calls.count { gone[path] = held }
        }
        guard TranscriptPresence.canJudge(
            root: tree.conversationsDirectory, lastScan: opened.lastScan, now: now)
        else {
            // No folder, no verdict: everything stands as last scanned.
            if persistCache { store.expire(opened, now: now) }
            return aggregate(known, kept: opened.history, now: now)
        }
        for (path, record) in known where files[path] == nil {
            // A conversation without its file in the folder is deleted,
            // whatever is left of its step log. Asked by name, never read off
            // the listing: one that failed looks like an empty folder.
            let conversation = tree.conversationURL(for: Self.conversationID(ofPath: path))
            if TranscriptPresence.isGone(conversation.path) || TranscriptPresence.isGone(path) {
                gone[path] = record
            } else {
                files[path] = record
            }
        }
        let cutoff = now.addingTimeInterval(-TranscriptScanner.timelineRetention)
        keep(gone, cached: known, live: files, in: &opened.history, cutoff: cutoff)
        opened.history.dropCovered(
            by: returned(counted(files, beside: opened.history), in: opened.history))

        if persistCache,
           let data = try? JSONEncoder().encode(CacheFile(version: Self.cacheVersion, files: files)) {
            store.save(opened, cache: data, now: now)
        }
        return aggregate(files, kept: opened.history, now: now)
    }

    /// The previous complete scan as its cache saved it, dated by the cache
    /// file's mtime (2026-11-21; see `LocalActivitySource.cachedScan`).
    public func cachedScan(now: Date) -> CachedScan? {
        guard let asOf = (try? FileManager.default.attributesOfItem(atPath: cacheURL.path))?[
            .modificationDate] as? Date
        else { return nil }
        let kept = KeptTokenHistoryStore(cacheURL: cacheURL).open(now: now).history
        guard let files = savedCache()?.files, !(files.isEmpty && kept.records.isEmpty)
        else { return nil }
        return CachedScan(scan: aggregate(files, kept: kept, now: now), asOf: asOf)
    }

    /// What each conversation counts. ONE CALL BELONGS TO ONE FILE: a forked
    /// conversation starts with a copy of the steps before its fork point,
    /// so the same call can sit in two transcripts. Files are visited
    /// smallest path first and a call an EARLIER file already counted is
    /// skipped — a total order every process agrees on, recomputed from the
    /// cache alone. Within one file nothing is deduplicated. A prompt is
    /// skipped only in a file that shares a call with an earlier one (a
    /// fork): prompts carry whole-second stamps, and three conversations
    /// started in the same second are three prompts.
    ///
    /// A call a DELETED conversation counted stays that conversation's, and
    /// one that is back beside its record goes first, so its record adds only
    /// what the file lacks (docs/MEASUREMENT.md "Kept history").
    private func counted(
        _ files: [String: AntigravityTranscript.Record], beside kept: KeptTokenHistory
    ) -> [String: AntigravityTranscript.Counted] {
        let claims = kept.claims
        var claimedCalls: Set<AntigravityTranscript.Call> = []
        var claimedPrompts: Set<AntigravityTranscript.Prompt> = []
        var result: [String: AntigravityTranscript.Counted] = [:]
        let order = files.keys
            .map { (path: $0, key: Self.key(ofPath: $0)) }
            .map { (path: $0.path, key: $0.key, second: kept.records[$0.key] == nil ? 1 : 0) }
            .sorted { ($0.second, $0.path) < ($1.second, $1.path) }
        for (path, key, _) in order {
            guard let record = files[path] else { continue }
            func isKept(_ identity: @autoclosure () -> UInt64) -> Bool {
                guard !claims.isEmpty, let claimant = claims[identity()] else { return false }
                return claimant != key
            }
            let calls = record.calls.filter {
                !claimedCalls.contains($0) && !isKept($0.identity)
            }
            let forked = calls.count < record.calls.count
            let prompts = record.prompts.filter {
                !(forked && (claimedPrompts.contains($0) || isKept($0.identity)))
            }
            claimedCalls.formUnion(record.calls)
            claimedPrompts.formUnion(record.prompts)
            result[path] = AntigravityTranscript.Counted(calls: calls, prompts: prompts)
        }
        return result
    }

    /// `…/brain/<id>/.system_generated/logs/transcript.jsonl` → its id.
    private static func conversationID(ofPath path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count >= 4 ? String(parts[parts.count - 4]) : path
    }

    private static func key(ofPath path: String) -> UInt64 {
        TranscriptScanner.stableHash(conversationID(ofPath: path))
    }

    /// Records what `gone` last counted, read off the cache those entries
    /// come from; `live` may hold copies no earlier scan saw.
    private func keep(
        _ gone: [String: AntigravityTranscript.Record],
        cached: [String: AntigravityTranscript.Record],
        live: [String: AntigravityTranscript.Record],
        in kept: inout KeptTokenHistory, cutoff: Date
    ) {
        guard !gone.isEmpty else { return }
        let last = counted(cached, beside: kept)
        var holders: [UInt64: Set<UInt64>] = [:]
        for files in [cached, live] {
            for (path, record) in files {
                for identity in record.identities {
                    holders[identity, default: []].insert(Self.key(ofPath: path))
                }
            }
        }
        let known = kept.sharedCalls
        for (path, record) in gone {
            guard let mine = last[path] else { continue }
            let own = mine.identities
            var entry = keptRecord(mine)
            entry.slots.removeAll { $0.t < cutoff }
            entry.counted = own.filter { (holders[$0]?.count ?? 0) > 1 || known.contains($0) }
            entry.elsewhere = record.identities.subtracting(own)
            kept.absorb(entry, key: Self.key(ofPath: path))
        }
    }

    private func keptRecord(_ counted: AntigravityTranscript.Counted) -> KeptTokenHistory.Record {
        let formatter = KeptTokenHistory.dayFormatter(calendar)
        var record = KeptTokenHistory.Record()
        for call in counted.calls {
            record.days[formatter.string(from: call.t), default: .init()]
                .add(.init(messages: 1, models: [call.model: call.tally]))
        }
        for prompt in counted.prompts {
            record.days[formatter.string(from: prompt.t), default: .init()].prompts += 1
        }
        // Summed per minute and model by the record's own rule.
        record.add(KeptTokenHistory.Record(slots: counted.calls.map(\.slot)))
        return record
    }

    /// The live conversations that have a record, by key.
    private func returned(
        _ counted: [String: AntigravityTranscript.Counted], in kept: KeptTokenHistory
    ) -> [UInt64: KeptTokenHistory.Record] {
        guard !kept.records.isEmpty else { return [:] }
        var live: [UInt64: KeptTokenHistory.Record] = [:]
        for (path, mine) in counted where kept.records[Self.key(ofPath: path)] != nil {
            live[Self.key(ofPath: path)] = keptRecord(mine)
        }
        return live
    }

    private func aggregate(
        _ files: [String: AntigravityTranscript.Record], kept: KeptTokenHistory, now: Date
    ) -> TranscriptScan {
        let counted = counted(files, beside: kept)
        var byDay: [Date: DailyActivity] = [:]
        var slots: [SlotKey: TokenTally] = [:]
        let timelineCutoff = now.addingTimeInterval(-TranscriptScanner.timelineRetention)

        func add(_ day: Date, messages: Int, prompts: Int, models: [String: TokenTally]) {
            var merged = byDay[day] ?? DailyActivity(day: day, tokens: 0, messages: 0)
            merged.messages += messages
            merged.prompts += prompts
            for (model, tally) in models {
                merged.tokens += tally.total
                merged.models[model, default: TokenTally()].add(tally)
            }
            byDay[day] = merged
        }
        func add(_ slot: TokenSlot) {
            guard slot.t >= timelineCutoff else { return }
            slots[SlotKey(t: slot.t, model: slot.model), default: TokenTally()].add(slot.tally)
        }

        for mine in counted.values {
            for call in mine.calls {
                add(
                    calendar.startOfDay(for: call.t), messages: 1, prompts: 0,
                    models: [call.model: call.tally])
                if call.t >= timelineCutoff { add(call.slot) }
            }
            for prompt in mine.prompts {
                add(calendar.startOfDay(for: prompt.t), messages: 0, prompts: 1, models: [:])
            }
        }
        for record in kept.remainders(live: returned(counted, in: kept)) {
            for (label, day) in record.days {
                guard let date = KeptTokenHistory.date(of: label, calendar: calendar) else { continue }
                add(date, messages: day.messages, prompts: day.prompts, models: day.models)
            }
            record.slots.forEach(add)
        }
        let timeline = slots
            .map { TokenSlot(t: $0.key.t, model: $0.key.model, tally: $0.value) }
            .sorted { $0.t != $1.t ? $0.t < $1.t : $0.model < $1.model }
        return TranscriptScan(daily: byDay.values.sorted { $0.day < $1.day }, timeline: timeline)
    }

    private struct SlotKey: Hashable {
        let t: Date
        let model: String
    }

    // MARK: Cache

    private struct CacheFile: Codable {
        var version: Int
        var files: [String: AntigravityTranscript.Record]

        enum CodingKeys: String, CodingKey { case version, files }
    }

    /// v1 (antigravity's first): per-file calls and prompts, kept whole so
    /// cross-file ownership recomputes from the cache.
    private static let cacheVersion = 1

    private func savedCache() -> CacheFile? {
        guard let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(CacheFile.self, from: data),
              cache.version == Self.cacheVersion
        else { return nil }
        return cache
    }
}

// MARK: - The CLI's home

/// Where things are in `~/.gemini/antigravity-cli`, and the only questions
/// asked of it before a transcript is read — answered by directory listings
/// and stats, never by opening a conversation database.
struct AntigravityHome: Sendable {
    let root: URL

    var conversationsDirectory: URL { root.appending(path: "conversations") }

    /// Conversation ids, from the names in `conversations/` — no `.db` is
    /// ever opened. Ids are UUID-shaped; anything else is ignored rather
    /// than turned into a path.
    func conversationIDs() -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(
            atPath: conversationsDirectory.path)
        else { return [] }
        return names.compactMap { name in
            guard name.hasSuffix(".db") else { return nil }
            let id = String(name.dropLast(3))
            return Self.isConversationID(id) ? id : nil
        }.sorted()
    }

    static func isConversationID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar)
                || ("A"..."F").contains(scalar) || scalar == "-"
        }
    }

    /// Asked only whether it exists; the database itself is never opened.
    func conversationURL(for id: String) -> URL {
        conversationsDirectory.appending(path: "\(id).db")
    }

    func transcriptURL(for id: String) -> URL {
        root.appending(path: "brain").appending(path: id)
            .appending(path: ".system_generated/logs/transcript.jsonl")
    }

    /// Whether any listed conversation has a transcript — the provider's
    /// "is there local data at all" question.
    func hasTranscripts() -> Bool {
        conversationIDs().contains {
            FileManager.default.fileExists(atPath: transcriptURL(for: $0).path)
        }
    }

    /// The newest write among the conversation files — what tells a window
    /// that rolled while the CLI sat idle from one that was spent unseen.
    func newestConversationWrite() -> Date? {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: conversationsDirectory.path)
        else { return nil }
        return names.compactMap { name -> Date? in
            guard name.hasSuffix(".db") || name.hasSuffix(".db-wal") else { return nil }
            let attributes = try? manager.attributesOfItem(
                atPath: conversationsDirectory.appending(path: name).path)
            return attributes?[.modificationDate] as? Date
        }.max()
    }
}

// MARK: - Transcript rows

/// One `transcript.jsonl`, reduced to what the meter may know.
enum AntigravityTranscript {
    /// The decoded slice of a row. Everything else on the row — `content`,
    /// `thinking`, `tool_calls` — is skipped by the decoder, never read
    /// into a value.
    struct Row: Decodable {
        let createdAt: String?
        let type: String?
        let source: String?
        let model: String?
        let inputTokens: Int?
        let cacheReadTokens: Int?
        let outputTokens: Int?

        enum CodingKeys: String, CodingKey {
            case createdAt = "created_at"
            case type
            case source
            case model
            case inputTokens = "input_tokens"
            case cacheReadTokens = "cache_read_tokens"
            case outputTokens = "output_tokens"
        }
    }

    /// One model call, whole — its identity across forked files is its
    /// timestamp, model and three counts together.
    struct Call: Codable, Hashable {
        let t: Date
        let model: String
        let input: Int
        let cacheRead: Int
        let output: Int

        var tally: TokenTally { TokenTally(input: input, output: output, cacheRead: cacheRead) }

        /// Its minute of the timeline.
        var slot: TokenSlot {
            TokenSlot(
                t: Date(timeIntervalSince1970: (t.timeIntervalSince1970 / 60).rounded(.down) * 60),
                model: model, tally: tally)
        }

        /// The same identity as one number, for the kept history.
        var identity: UInt64 {
            TranscriptScanner.stableHash(
                "\(t.timeIntervalSince1970)|\(model)|\(input)|\(cacheRead)|\(output)")
        }

        enum CodingKeys: String, CodingKey { case t, model, input, cacheRead, output }
    }

    /// One typed (or handed-over) prompt.
    struct Prompt: Codable, Hashable {
        let t: Date
        let source: String

        var identity: UInt64 {
            TranscriptScanner.stableHash("prompt|\(t.timeIntervalSince1970)|\(source)")
        }

        enum CodingKeys: String, CodingKey { case t, source }
    }

    /// The part of a transcript its own file counts.
    struct Counted {
        let calls: [Call]
        let prompts: [Prompt]

        var identities: Set<UInt64> {
            Set(calls.map(\.identity)).union(prompts.map(\.identity))
        }
    }

    struct Record: Codable {
        let mtime: Date
        let size: Int
        let calls: [Call]
        let prompts: [Prompt]

        var identities: Set<UInt64> { Counted(calls: calls, prompts: prompts).identities }

        enum CodingKeys: String, CodingKey { case mtime, size, calls, prompts }
    }

    /// Nil when the file can't be read right now — the caller keeps what it
    /// had rather than caching an empty file.
    static func parse(url: URL, mtime: Date, size: Int) -> Record? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data: data, mtime: mtime, size: size)
    }

    /// The most tokens one call can plausibly report. A count beyond it is
    /// garbage, and summing garbage could overflow — the row is no call.
    static let maxTokensPerCall = 1_000_000_000_000

    /// A line that doesn't decode — the CLI's half-written last line, or a
    /// shape this build doesn't know — is skipped; a growing file changes
    /// its size, so the next pass reads it whole.
    static func parse(data: Data, mtime: Date, size: Int) -> Record {
        var calls: [Call] = []
        var prompts: [Prompt] = []
        let decoder = JSONDecoder()
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let row = try? decoder.decode(Row.self, from: Data(line)),
                  let stamp = row.createdAt.flatMap(FlexibleISO8601.date(from:))
            else { continue }
            if row.type == "USER_INPUT", row.source == "USER_EXPLICIT" {
                prompts.append(Prompt(t: stamp, source: "USER_EXPLICIT"))
                continue
            }
            // A call needs both halves stated: a row missing one is not a
            // call with zero tokens. A missing cache read is 0 — the CLI
            // writes an explicit 0 when nothing was cached.
            let plausible = 0...maxTokensPerCall
            guard let model = row.model, !model.isEmpty,
                  let input = row.inputTokens, let output = row.outputTokens,
                  plausible.contains(input), plausible.contains(output),
                  plausible.contains(row.cacheReadTokens ?? 0)
            else { continue }
            let call = Call(
                t: stamp, model: AntigravityModels.baseID(model), input: input,
                cacheRead: row.cacheReadTokens ?? 0, output: output)
            guard call.tally.total > 0 else { continue }
            calls.append(call)
        }
        return Record(mtime: mtime, size: size, calls: calls, prompts: prompts)
    }
}

// MARK: - Model ids

enum AntigravityModels {
    /// The thinking-effort words the CLI appends to a model id
    /// (`gemini-4-neon-xhigh`). An ALLOWLIST: a model's own name often ends
    /// in a word too (`-lite`, `-preview`, `-trial`, and `-max`, as in
    /// `gpt-5.1-codex-max`), so anything not listed stays on the id — and
    /// goes unpriced — rather than being guessed away.
    static let effortWords: Set<String> = ["minimal", "low", "medium", "high", "xhigh"]

    /// The id a call is tallied and priced under: effort stripped, since
    /// the effort's cost already shows as thinking tokens in output.
    static func baseID(_ raw: String) -> String {
        guard let dash = raw.lastIndex(of: "-") else { return raw }
        let suffix = raw[raw.index(after: dash)...].lowercased()
        let base = raw[..<dash]
        guard effortWords.contains(suffix), !base.isEmpty else { return raw }
        return String(base)
    }
}
