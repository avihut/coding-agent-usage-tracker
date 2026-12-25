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

    /// The same for the same sentence and sign-in, in every run of the app, so
    /// that it is told once. `account` is in it because two people can use one
    /// home by turns, and each has a reset of their own. Nil for a sentence
    /// that doesn't speak of a reset.
    func resetKey(account: String) -> String? {
        guard speaksOfReset else { return nil }
        return SHA256.hash(data: Data("\(account)\n\(headline)\n\(text ?? "")".utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
