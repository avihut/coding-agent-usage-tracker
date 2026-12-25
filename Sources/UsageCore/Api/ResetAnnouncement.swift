import CryptoKit
import Foundation

/// A vendor's sentence that speaks of a reset (spec §10 amendment
/// 2026-12-25): something free that is gone for good once its day has passed,
/// so it is told loudly where every other offer is told quietly.
///
/// ONE YES OR NO, and nothing else is read. Which reset, how many and until
/// when are in the sentence, for the person to read there.
extension VendorWords {
    /// Whether a word that begins with "reset" is in it, so not "preset".
    /// Simple boundaries: by the default ones "a.example/reset.html" has no
    /// such word.
    var speaksOfReset: Bool {
        let word = /\breset/.ignoresCase().wordBoundaryKind(.simple)
        return [headline, text ?? ""].contains { $0.contains(word) }
    }

    /// The same for the same sentence, in every run of the app, so that it is
    /// told once. Nil for one that doesn't speak of a reset.
    var resetKey: String? {
        guard speaksOfReset else { return nil }
        return SHA256.hash(data: Data("\(headline)\n\(text ?? "")".utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// The digest's word that a reset was announced to an account (2026-12-25,
/// additive). It carries no date: none of ours exists.
public struct AnnouncedReset: Codable, Sendable, Equatable {
    /// Names the sentence. With the account it says what was told already.
    public let key: String
    public let words: VendorWords

    /// From the offers the digest shows. Nil rather than empty, and one for
    /// two offers that carry the same sentence.
    static func among(_ promotions: [PromotionStatus]?) -> [AnnouncedReset]? {
        var found: [AnnouncedReset] = []
        for words in (promotions ?? []).compactMap(\.words) {
            guard let key = words.resetKey, !found.contains(where: { $0.key == key }) else { continue }
            found.append(AnnouncedReset(key: key, words: words))
        }
        return found.isEmpty ? nil : found
    }
}
