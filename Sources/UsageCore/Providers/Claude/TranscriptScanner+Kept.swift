import Foundation

/// The half of a scan that deals with transcripts Claude Code has deleted
/// (docs/MEASUREMENT.md "Kept history"): telling a deletion from a walk that
/// didn't see a file, turning a gone transcript's last cache entry into a
/// record, and settling which file counts a call when one of the holders no
/// longer exists.
extension TranscriptScanner {
    /// A transcript's own name, whatever project folder it sits in:
    /// `<session>.jsonl`, or `<session>/subagents/…` for a part.
    static func transcriptKey(_ path: String) -> UInt64 {
        guard let range = path.range(of: "/subagents/") else {
            return stableHash(URL(fileURLWithPath: path).lastPathComponent)
        }
        let session = URL(fileURLWithPath: String(path[..<range.lowerBound])).lastPathComponent
        return stableHash(session + path[range.lowerBound...])
    }

    private static func callCount(_ entry: FileEntry) -> Int { entry.calls.utf8.count / 24 }

    /// Fewer calls than it held: an older copy was put back over it.
    static func shrank(_ entry: FileEntry, from old: FileEntry) -> Bool {
        callCount(entry) < callCount(old)
    }

    /// Which file counts each call. One call can appear in several
    /// transcripts — echoed into every subagent forked from it, and copied
    /// forward when a session resumes — and exactly one may count it.
    ///
    /// A call a gone transcript counted stays that transcript's: its copies
    /// have no owner here, unless the transcript itself is back. One that is
    /// back beside its record owns its calls ahead of anyone, so what the
    /// record still adds is only what the file lacks.
    static func owners(
        of files: [String: FileEntry], beside kept: KeptTokenHistory
    ) -> [UInt64: String] {
        struct Held {
            let returned: Bool
            let rank: UInt32
            let path: String
        }
        let claims = kept.claims
        var owners: [UInt64: Held] = [:]
        for (path, entry) in files {
            let key = kept.records.isEmpty ? 0 : transcriptKey(path)
            let record = kept.records[key]
            for call in decodeCalls(entry.calls) {
                if let claimant = claims[call.hash], claimant != key { continue }
                let mine = Held(
                    returned: record.map { !$0.elsewhere.contains(call.hash) } ?? false,
                    rank: call.rank, path: path)
                guard let held = owners[call.hash] else {
                    owners[call.hash] = mine
                    continue
                }
                let wins = mine.returned != held.returned ? mine.returned
                    : mine.rank != held.rank ? mine.rank > held.rank : mine.path < held.path
                if wins { owners[call.hash] = mine }
            }
        }
        return owners.mapValues(\.path)
    }

    /// Records what `gone` last counted. `cached` is the whole cache those
    /// entries come from — they were counted beside each other, so who owned
    /// what is read off it — and `live` what this scan found, which may hold
    /// copies no earlier scan saw.
    func keep(
        _ gone: [String: FileEntry], cached: [String: FileEntry], live: [String: FileEntry],
        in kept: inout KeptTokenHistory, cutoff: Date
    ) {
        guard !gone.isEmpty else { return }
        let owners = Self.owners(of: cached, beside: kept)
        // Only the gone transcripts' own calls matter: which of them does
        // any OTHER transcript hold, or has a record already seen shared?
        var holder: [UInt64: UInt64] = [:]
        var shared = kept.sharedCalls
        for (path, entry) in gone {
            let key = Self.transcriptKey(path)
            for call in Self.decodeCalls(entry.calls) {
                if let other = holder.updateValue(key, forKey: call.hash), other != key {
                    shared.insert(call.hash)
                }
            }
        }
        for files in [cached, live] {
            for (path, entry) in files {
                let key = Self.transcriptKey(path)
                for call in Self.decodeCalls(entry.calls) {
                    if let mine = holder[call.hash], mine != key { shared.insert(call.hash) }
                }
            }
        }
        for (path, entry) in gone {
            let calls = Self.decodeCalls(entry.calls).map(\.hash)
            var record = Self.record(of: entry)
            record.slots.removeAll { $0.t < cutoff }
            record.counted = Set(calls.filter { owners[$0] == path && shared.contains($0) })
            record.elsewhere = Set(calls.filter { owners[$0] != path })
            kept.absorb(record, key: Self.transcriptKey(path))
        }
    }

    private static func record(of entry: FileEntry) -> KeptTokenHistory.Record {
        KeptTokenHistory.Record(
            days: entry.days.mapValues {
                KeptTokenHistory.Day(messages: $0.messages, models: $0.models)
            },
            slots: entry.slots)
    }

    /// The live transcripts that have a record, by key — what each record is
    /// judged beside.
    static func returned(
        _ files: [String: FileEntry], in kept: KeptTokenHistory
    ) -> [UInt64: KeptTokenHistory.Record] {
        guard !kept.records.isEmpty else { return [:] }
        var live: [UInt64: KeptTokenHistory.Record] = [:]
        for (path, entry) in files {
            let key = transcriptKey(path)
            guard kept.records[key] != nil else { continue }
            live[key, default: KeptTokenHistory.Record()].add(record(of: entry))
        }
        return live
    }
}
