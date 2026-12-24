import Foundation

/// The promotions Claude Code caches among its feature flags in
/// `.claude.json` (spec §10 amendment 2026-12-24). Undocumented, and an
/// offer's entry has a code name that changes with every offer, so an entry
/// is recognised by its SHAPE and its name is never looked at. Anything
/// absent, malformed or renamed reads as "no promotion", never as an error.
///
/// Only the four fields in `Entry` are decoded. An offer also carries an id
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
            .sorted { ($0.startsAt, $0.endsAt, $0.label) < ($1.startsAt, $1.endsAt, $1.label) }
    }

    private struct FlagKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private struct Entry: Decodable {
        /// All three together are what makes an entry an offer: the banner
        /// animation has no label, the holiday letter no `to`.
        let from: String
        let to: String
        let label: String
        let partialLabel: String?

        private enum CodingKeys: String, CodingKey { case from, to, label, partialLabel }

        init(from decoder: any Decoder) throws {
            let entry = try decoder.container(keyedBy: CodingKeys.self)
            from = try entry.decode(String.self, forKey: .from)
            to = try entry.decode(String.self, forKey: .to)
            label = try entry.decode(String.self, forKey: .label)
            partialLabel = try? entry.decode(String.self, forKey: .partialLabel)
        }

        func promotion(hasBanner: Bool) -> Promotion? {
            guard let startsAt = FlexibleISO8601.date(from: from),
                  let endsAt = FlexibleISO8601.date(from: to),
                  endsAt > startsAt,
                  endsAt.timeIntervalSince(startsAt) <= ClaudePromotions.longestOffer,
                  let label = ClaudePromotions.plain(label),
                  hasBanner || ClaudePromotions.statesAnAmount(label)
            else { return nil }
            // "Up to 2x" is the more careful claim of the two.
            return Promotion(
                label: partialLabel.flatMap(ClaudePromotions.plain) ?? label,
                startsAt: startsAt, endsAt: endsAt)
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
}
