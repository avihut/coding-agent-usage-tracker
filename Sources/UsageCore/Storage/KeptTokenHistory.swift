import Foundation

/// What the totals keep of transcripts their agent has deleted
/// (docs/MEASUREMENT.md "Kept history", docs/PRIVACY.md): numbers per day
/// and model, and per minute for as long as the scanners' own timeline
/// reaches. No title, prompt, folder or branch.
///
/// ONLY transcripts that are gone have a record, keyed by a hash of the
/// transcript's own name — the same wherever the file sits, so a moved or
/// restored file meets its record again. What a record adds is always
/// judged beside the live transcript of that key (`missing`), which is what
/// makes keeping one by mistake harmless: once the file is back, it counts.
struct KeptTokenHistory: Sendable, Equatable {
    struct Day: Sendable, Equatable {
        var messages = 0
        var prompts = 0
        var models: [String: TokenTally] = [:]

        var isEmpty: Bool { messages == 0 && prompts == 0 && models.isEmpty }

        mutating func add(_ other: Day) {
            messages += other.messages
            prompts += other.prompts
            for (model, tally) in other.models { models[model, default: TokenTally()].add(tally) }
        }
    }

    struct Record: Sendable, Equatable {
        /// By local day, `yyyy-MM-dd`.
        var days: [String: Day] = [:]
        /// Per minute, never older than the timeline's retention. Stored
        /// apart from the days (`KeptTokenHistoryStore`): losing these costs
        /// past windows their curves, never a total.
        var slots: [TokenSlot] = []
        /// Calls this transcript counted that another transcript also holds:
        /// no other may count them while this record stands.
        var counted: Set<UInt64> = []
        /// Calls it held and another transcript counted.
        var elsewhere: Set<UInt64> = []
        /// Counted under an older parsing rule, so its call count can't be
        /// compared with a live file's: any live copy replaces it.
        var olderRule = false

        var calls: Int { days.values.reduce(0) { $0 + $1.messages } }
        var prompts: Int { days.values.reduce(0) { $0 + $1.prompts } }
        var isEmpty: Bool { days.values.allSatisfy(\.isEmpty) }

        /// A transcript only ever grows, so a live one with at least as many
        /// calls holds everything the record does.
        func isCovered(by live: Record) -> Bool {
            if olderRule, !live.isEmpty { return true }
            return live.calls >= calls && live.prompts >= prompts
        }

        /// What this record states and the live transcript lacks: all of it
        /// with no live one, nothing when it is covered, else — an older copy
        /// came back — the difference per day, minute and model.
        func missing(from live: Record?) -> Record {
            guard let live else { return self }
            guard !isCovered(by: live) else { return Record() }
            var rest = Record()
            for (day, mine) in days {
                let theirs = live.days[day] ?? Day()
                var left = Day(
                    messages: max(0, mine.messages - theirs.messages),
                    prompts: max(0, mine.prompts - theirs.prompts))
                for (model, tally) in mine.models {
                    let more = tally.exceeding(theirs.models[model] ?? TokenTally())
                    if more.total > 0 { left.models[model] = more }
                }
                if !left.isEmpty { rest.days[day] = left }
            }
            var present: [SlotKey: TokenTally] = [:]
            for slot in live.slots { present[SlotKey(slot), default: TokenTally()].add(slot.tally) }
            rest.slots = slots.compactMap { slot in
                let more = slot.tally.exceeding(present[SlotKey(slot)] ?? TokenTally())
                return more.total > 0 ? TokenSlot(t: slot.t, model: slot.model, tally: more) : nil
            }
            return rest
        }

        mutating func add(_ other: Record) {
            for (day, count) in other.days { days[day, default: Day()].add(count) }
            var merged: [SlotKey: TokenTally] = [:]
            for slot in slots + other.slots { merged[SlotKey(slot), default: TokenTally()].add(slot.tally) }
            slots = merged
                .map { TokenSlot(t: $0.key.t, model: $0.key.model, tally: $0.value) }
                .sorted { ($0.t, $0.model) < ($1.t, $1.model) }
        }
    }

    private struct SlotKey: Hashable {
        let t: Date
        let model: String
        init(_ slot: TokenSlot) {
            t = slot.t
            model = slot.model
        }
    }

    var records: [UInt64: Record] = [:]

    /// A transcript went away, or came back shorter than it was: keep what
    /// it last counted. Idempotent, so a save interrupted before the cache
    /// dropped the entry can simply run again.
    mutating func absorb(_ record: Record, key: UInt64) {
        guard !record.isEmpty else { return }
        guard let held = records[key] else {
            records[key] = record
            return
        }
        // Figures from an older rule never disturb exact ones.
        if record.olderRule, !held.olderRule { return }
        var merged = record
        merged.add(held.missing(from: record))
        merged.counted.formUnion(held.counted)
        merged.elsewhere = merged.elsewhere.union(held.elsewhere).subtracting(merged.counted)
        records[key] = merged
    }

    /// Forgets the records whose transcript is back in full.
    mutating func dropCovered(by live: [UInt64: Record]) {
        records = records.filter { key, record in
            live[key].map { !record.isCovered(by: $0) } ?? true
        }
    }

    /// What the records add to the totals beside the live transcripts.
    func remainders(live: [UInt64: Record]) -> [Record] {
        records.map { $0.value.missing(from: live[$0.key]) }
    }

    /// Call → the record that counted it.
    var claims: [UInt64: UInt64] {
        var owner: [UInt64: UInt64] = [:]
        for key in records.keys.sorted() {
            for call in records[key]?.counted ?? [] where owner[call] == nil { owner[call] = key }
        }
        return owner
    }

    /// Every call known to sit in more than one transcript.
    var sharedCalls: Set<UInt64> {
        records.values.reduce(into: []) { $0.formUnion($1.counted.union($1.elsewhere)) }
    }

    // MARK: Days

    static func dayFormatter(_ calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    /// The local midnight a label names — by calendar arithmetic, because a
    /// zone that changes its clocks at midnight has a day without one, which
    /// a formatter refuses to parse.
    static func date(of label: String, calendar: Calendar) -> Date? {
        let parts = label.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            .map { calendar.startOfDay(for: $0) }
    }
}

extension TokenTally {
    /// Kind by kind, what this tally states beyond the other; never negative.
    fileprivate func exceeding(_ other: TokenTally) -> TokenTally {
        TokenTally(
            input: max(0, input - other.input), output: max(0, output - other.output),
            cacheCreation: max(0, cacheCreation - other.cacheCreation),
            cacheRead: max(0, cacheRead - other.cacheRead),
            cacheCreation1h: max(0, cacheCreation1h - other.cacheCreation1h))
    }
}
