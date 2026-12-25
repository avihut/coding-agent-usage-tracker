import Foundation

/// The promotions Claude Code caches among its feature flags in
/// `.claude.json` (spec §10 amendment 2026-12-24). Undocumented, and an
/// offer's entry has a code name that changes with every offer, so an entry
/// is recognised by its SHAPE and its name is never looked at. Anything
/// absent, malformed or renamed reads as "no promotion", never as an error.
///
/// TWO SHAPES. Both have a `from` and a `to`, in order and at most
/// `longestOffer` apart, and then
/// - a short plain `label` that states an amount, or stands beside a banner; or
/// - a `notice`: a sentence of three words or more (`VendorWords`). It counts
///   without a label, because something free may be announced that way.
/// The snow has two dates and neither; the letter has no `to`.
///
/// Only the five fields in `Entry` are decoded. An offer also carries an id
/// tied to the account: it has no property here on purpose, so it can't
/// reach the digest, a file or a log.
struct ClaudePromotions: Decodable {
    let promotions: [Promotion]

    /// The list of banners Claude Code shows beside its limits. Only whether
    /// it is empty counts: its text says when an offer ends in prose.
    private static let bannersKey = "tengu_rate_limit_promo_notices"

    init(from decoder: any Decoder) throws {
        let flags = try decoder.container(keyedBy: FlagKey.self)
        let banners = try? flags.nestedUnkeyedContainer(forKey: FlagKey(Self.bannersKey))
        let hasBanner = (banners?.count ?? 0) > 0
        promotions = flags.allKeys
            .compactMap { try? flags.decode(Entry.self, forKey: $0) }
            .compactMap { $0.promotion(hasBanner: hasBanner) }
            .sorted { ($0.startsAt, $0.endsAt, $0.caption) < ($1.startsAt, $1.endsAt, $1.caption) }
    }

    private struct FlagKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private struct Entry: Decodable {
        let from: String
        let to: String
        let label: String?
        let partialLabel: String?
        let notice: String?

        private enum CodingKeys: String, CodingKey { case from, to, label, partialLabel, notice }

        init(from decoder: any Decoder) throws {
            let entry = try decoder.container(keyedBy: CodingKeys.self)
            from = try entry.decode(String.self, forKey: .from)
            to = try entry.decode(String.self, forKey: .to)
            label = try? entry.decode(String.self, forKey: .label)
            partialLabel = try? entry.decode(String.self, forKey: .partialLabel)
            notice = try? entry.decode(String.self, forKey: .notice)
        }

        func promotion(hasBanner: Bool) -> Promotion? {
            guard let startsAt = FlexibleISO8601.date(from: from),
                  let endsAt = FlexibleISO8601.date(from: to),
                  endsAt > startsAt,
                  endsAt.timeIntervalSince(startsAt) <= ClaudePromotions.longestOffer
            else { return nil }
            let words = notice.flatMap {
                VendorWords(untrusted: $0, source: "Anthropic's words, from Claude Code")
            }
            guard let label = label.flatMap(ClaudePromotions.plain),
                  hasBanner || ClaudePromotions.statesAnAmount(label)
            else {
                return words.map {
                    Promotion(label: nil, startsAt: startsAt, endsAt: endsAt, words: $0)
                }
            }
            // "Up to 2x" is the more careful claim of the two.
            let partial = partialLabel.flatMap(ClaudePromotions.plain)
            let shown = partial ?? label
            return Promotion(
                label: shown, startsAt: startsAt, endsAt: endsAt,
                multiplier: ClaudePromotions.multiplier([label, partial].compactMap { $0 }),
                tellsEnd: ClaudePromotions.statesAnAmount(shown), words: words)
        }
    }

    /// Something that runs for longer is how the plan works, not an offer —
    /// and the forecast learns nothing from an offer's days.
    static let longestOffer: TimeInterval = 92 * 86400
    static let longestLabel = 24

    /// The label as plain text, or nil: it comes from a server through a file,
    /// so it is one short line of ordinary characters and never a link.
    static func plain(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= longestLabel,
              text.wholeMatch(of: /(?:[\p{L}\p{N} %+×'’&,–-]|\.(?=\p{N}))+/) != nil
        else { return nil }
        return text
    }

    /// "2x", "1.5×", "50%".
    static func statesAnAmount(_ label: String) -> Bool {
        label.firstMatch(of: /\d\s?(?:[x×%])/.ignoresCase()) != nil
    }

    /// The most the offer multiplies usage by: "2x" and "Up to 2x" are 2, "50%
    /// more" is 1.5. Nil for anything less plain ("50%", "50% off", "2–3x"),
    /// and when the entry's labels don't say the same: the forecast then stays
    /// what it would be without an offer.
    static func multiplier(_ labels: [String]) -> Double? {
        let stated = labels.filter(statesAnAmount).map(multiplier(in:))
        guard let first = stated.first, stated.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    /// More than this is a plan's name ("20x"), not an offer.
    private static let largestMultiplier = 10.0

    private static func multiplier(in label: String) -> Double? {
        let amount = /(\d+(?:[.,]\d+)?)\s?(?:[x×](?![\p{L}\p{N}])|(%)\s+more\b)/.ignoresCase()
        guard label.matches(of: /\d+(?:[.,]\d+)?/).count == 1,
              let match = label.firstMatch(of: amount),
              let number = Double(match.1.replacing(",", with: "."))
        else { return nil }
        let multiplier = match.2 == nil ? number : 1 + number / 100
        return multiplier > 1 && multiplier <= largestMultiplier ? multiplier : nil
    }
}
