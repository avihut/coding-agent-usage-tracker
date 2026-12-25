import Foundation

/// `usage-cli promotions` — the offers running for the account (2026-12-24),
/// one a line; nothing at all, exit 0, when there are none. A list with no
/// fields, like `limits`: `--json` (the only one with the vendor's sentence)
/// and `--raw` are the machine forms.
extension DigestQuery {
    private static let promotionColumns = ["label", "starts_at", "ends_at"]

    static func runPromotions(
        parsed: ParsedArgs, digest: LiveState, now: Date, json: Bool, raw: Bool
    ) -> QueryOutput {
        guard parsed.positionals.isEmpty else { return badQuery("promotions takes no selector") }
        // A digest nobody has rewritten since an offer ended says nothing.
        let running = (digest.engine.promotions ?? []).filter { $0.promotion.isRunning(at: now) }
        if json { return ok(DigestQueryFormat.jsonValue(running)) }
        guard !running.isEmpty else { return ok("") }
        if raw {
            let unix = parsed.flags["unix"] != nil
            let stamp = { (date: Date) in
                unix ? String(Int(date.timeIntervalSince1970)) : DigestQueryFormat.iso(date)
            }
            return ok(DigestQueryFormat.tsv(
                running.map { [$0.label, stamp($0.startsAt), stamp($0.endsAt)] },
                header: parsed.flags["header"] != nil ? promotionColumns : nil))
        }
        return ok(running.map { [$0.caption, $0.endsCaption].filter { !$0.isEmpty }.joined(separator: " · ") }
            .joined(separator: "\n"))
    }
}
