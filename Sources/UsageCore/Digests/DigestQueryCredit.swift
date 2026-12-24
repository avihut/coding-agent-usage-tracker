import Foundation

/// `usage-cli credit [left|limit|used|ends|currency]` — the promotional
/// credit (2026-12-24). Its own noun rather than fields on `spend`: that one
/// answers for PAID credits, and a script reading `spend left` must not
/// start getting another kind of money.
extension DigestQuery {
    static let creditFields = ["left", "limit", "used", "ends", "currency"]

    static func runCredit(parsed: ParsedArgs, digest: LiveState, now: Date, json: Bool) -> QueryOutput {
        guard parsed.positionals.count <= 1 else { return badQuery("too many arguments") }
        // A digest nobody has rewritten since the credit ended says nothing.
        let credit = digest.engine.promoCredit.flatMap { $0.credit.hasEnded(at: now) ? nil : $0 }
        func resolve(_ name: String, asJSON: Bool) -> QueryOutput {
            creditField(name, credit: credit, parsed: parsed, json: asJSON)
        }
        if let output = multiFieldOutput(
            noun: "credit", parsed: parsed, positionalField: parsed.positionals.first, json: json,
            header: parsed.flags["header"] != nil, resolve: resolve) {
            return output
        }
        if let field = parsed.positionals.first { return resolve(field, asJSON: json) }
        guard let credit else { return ok(json ? "null" : "") }
        if json { return ok(DigestQueryFormat.jsonValue(credit)) }
        if parsed.flags["raw"] != nil { return badQuery("raw needs a field — e.g. `credit left`") }
        let line = [credit.caption, credit.endsCaption].compactMap(\.self).joined(separator: " · ")
        // It rides the limits fetch, as the spend line does.
        return ok(withStaleSuffix(withAsOfSuffix(line, digest: digest), digest: digest))
    }

    /// An absent credit answers every known field with an absent value (exit
    /// 0), as `spend` does; only an unknown name is a bad query.
    private static func creditField(
        _ field: String, credit: PromoCreditStatus?, parsed: ParsedArgs, json: Bool
    ) -> QueryOutput {
        switch field {
        case "left": return DigestQueryFormat.numberField(credit?.remaining, json: json)
        case "limit": return DigestQueryFormat.numberField(credit?.limit, json: json)
        case "used":
            return DigestQueryFormat.numberField(credit.map { max(0, $0.limit - $0.remaining) }, json: json)
        case "ends":
            return DigestQueryFormat.dateField(
                credit?.endsAt, json: json, unix: parsed.flags["unix"] != nil,
                relative: parsed.flags["relative"] != nil, caption: credit?.endsCaption)
        case "currency": return DigestQueryFormat.textField(credit?.currency, json: json)
        default: return unknownField(noun: "credit", field: field)
        }
    }
}
