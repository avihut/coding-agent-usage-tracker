import Foundation

/// When this account's promotions ran — `promotions.json` beside its
/// `history.json`: the dates, and the number an offer's label states. Same
/// atomic-rewrite, best-effort idiom and the same single writer.
///
/// Kept apart from the notices on purpose. The forecast must not learn from
/// an offer's days for as long as the samples of those days are kept, long
/// after the agent's own record has forgotten the offer; a notice can be
/// dismissed, dropped by the ledger's cap, or never have been shown.
public struct PromotionDates: Sendable {
    public private(set) var offers: [OfferSpan]
    public var spans: [DateInterval] { offers.map(\.interval) }
    public let fileURL: URL

    /// As long as the samples taken during the offer (`UsageHistory`).
    static let retention: TimeInterval = 56 * 86400

    private struct File: Codable {
        var version: Int
        var spans: [Span]
    }

    private struct Span: Codable {
        let startsAt: Date
        let endsAt: Date
        /// Absent in files written before 2026-12-25, and when unknown.
        let multiplier: Double?
    }

    public init(directory: URL) {
        fileURL = directory.appending(path: "promotions.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = (try? Data(contentsOf: fileURL)).flatMap { try? decoder.decode(File.self, from: $0) }
        offers = (file?.spans ?? []).filter { $0.endsAt > $0.startsAt }.map {
            OfferSpan(interval: DateInterval(start: $0.startsAt, end: $0.endsAt), multiplier: $0.multiplier)
        }
    }

    /// Remembers the offers that have begun. One already known follows its
    /// record's end, so an offer extended or cut short is remembered as it
    /// really ran. Returns whether anything changed.
    ///
    /// `completeAsOf` is when the record was written, given only if it can be
    /// trusted to list everything still on: a known offer it leaves out was
    /// ended early, by then at the latest. Listed again, it gets its end back.
    @discardableResult
    mutating func remember(
        _ promotions: [Promotion], completeAsOf: Date? = nil, now: Date
    ) -> Bool {
        var known = offers.filter { now.timeIntervalSince($0.interval.end) <= Self.retention }
        // Whole seconds, as the file keeps them.
        let whole = { (date: Date, rule: FloatingPointRoundingRule) in
            Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(rule))
        }
        for promotion in promotions
        where promotion.startsAt <= now && now.timeIntervalSince(promotion.endsAt) <= Self.retention {
            let start = whole(promotion.startsAt, .down)
            known.removeAll { $0.interval.start == start }
            known.append(OfferSpan(
                interval: DateInterval(start: start, end: whole(promotion.endsAt, .up)),
                multiplier: promotion.multiplier))
        }
        if let cut = completeAsOf.map({ whole($0, .up) }) {
            let listed = Set(promotions.map { whole($0.startsAt, .down) })
            known = known.map { offer in
                let ran = offer.interval
                return ran.start < cut && cut < ran.end && !listed.contains(ran.start)
                    ? OfferSpan(interval: DateInterval(start: ran.start, end: cut), multiplier: offer.multiplier)
                    : offer
            }
        }
        known.sort { $0.interval.start < $1.interval.start }
        guard known != offers else { return false }
        offers = known
        persist()
        return true
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let file = File(version: 1, spans: offers.map {
                Span(startsAt: $0.interval.start, endsAt: $0.interval.end, multiplier: $0.multiplier)
            })
            try encoder.encode(file).write(to: fileURL, options: .atomic)
        } catch {
            // Forecast quality is an enhancement; it never breaks a refresh.
        }
    }
}
