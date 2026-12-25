import Foundation

/// `usage-cli resets [count]` — the limit resets the account has saved
/// (2026-12-25). It prints what the engine found out and never asks itself.
/// "None" and "don't know" are different answers: `count` prints 0 only when
/// the vendor's list is clear, and nothing at all when it isn't.
extension DigestQuery {
    private static let resetColumns = ["kind", "count", "ends_at", "availability"]

    static func runResets(
        parsed: ParsedArgs, digest: LiveState, now: Date, json: Bool, raw: Bool
    ) -> QueryOutput {
        guard parsed.positionals.count <= 1 else { return badQuery("too many arguments") }
        let resets = digest.engine.savedResets
        let groups = resets?.groups(at: now) ?? []
        if let field = parsed.positionals.first {
            guard field == "count" else { return unknownField(noun: "resets", field: field) }
            return DigestQueryFormat.intField(
                resets?.isKnown(at: now) == true ? groups.filter(\.isAvailable).reduce(0) { $0 + $1.count } : nil, json: json)
        }
        if json { return ok(resets.map { DigestQueryFormat.jsonValue($0) } ?? "null") }
        if raw {
            guard resets?.isKnown(at: now) == true else { return ok("") }
            let unix = parsed.flags["unix"] != nil
            let stamp = { (date: Date) in
                unix ? String(Int(date.timeIntervalSince1970)) : DigestQueryFormat.iso(date)
            }
            return ok(DigestQueryFormat.tsv(
                groups.map { [$0.kind, String($0.count), $0.endsAt.map(stamp) ?? "", $0.availability] },
                header: parsed.flags["header"] != nil ? resetColumns : nil))
        }
        switch resets?.stateValue {
        case .known where groups.isEmpty:
            return ok(resets?.isKnown(at: now) == true ? "no saved resets" : "saved resets not checked yet")
        case .known:
            return ok(groups.map { group in
                [group.caption, group.endsCaption, group.blockedCaption, resets?.asOfCaption]
                    .compactMap(\.self).joined(separator: " · ")
            }.joined(separator: "\n"))
        case .cantCheck:
            guard let problem = resets?.problem else { return ok("") }
            let line = "\(problem.caption.replacingOccurrences(of: "check since", with: "check saved resets since")): \(problem.shortReason)"
            return ok([line, problem.lastKnown].compactMap(\.self).joined(separator: "\n"))
        case .waiting:
            return ok("saved resets not checked yet")
        case .off, nil:
            return ok("")
        }
    }
}
