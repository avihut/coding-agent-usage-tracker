import Foundation

/// Which of a rollout's `token_count` events are model calls — the one rule
/// the scan and the session detail share, fed a rollout's events in order.
///
/// Codex also writes the event with no call behind it (a fresh limits
/// snapshot over the same usage, seconds to minutes later), and adding up
/// `last_token_usage` counted those twice. The running total is the proof: a
/// call always moves it. Equal usage alone is not — two calls can cost the
/// same. So an event is dropped only when it repeats BOTH the previous call's
/// usage and a running total that can be trusted; anything less is counted.
/// (docs/MEASUREMENT.md "Codex's calls")
struct CodexCallCounter {
    private typealias Usage = CodexRollouts.RolloutLine.TokenUsage

    /// The last call that came with a trustworthy total, as long as every
    /// event since agrees with it.
    private var previous: (last: Usage, total: Usage)?

    /// The event's tally, or nil when no call is behind it.
    mutating func tally(for info: CodexRollouts.RolloutLine.TokenInfo?) -> TokenTally? {
        guard let info, let last = info.lastTokenUsage else { return nil }
        let cached = last.cachedInputTokens ?? 0
        let tally = TokenTally(
            input: max(0, (last.inputTokens ?? 0) - cached),
            output: last.outputTokens ?? 0,
            cacheRead: cached)
        let total = Self.runningTotal(info.totalTokenUsage, containing: last)
        guard tally.total > 0 else {
            // Never a call; it says nothing unless it moves the total.
            if total != previous?.total { previous = nil }
            return nil
        }
        if let previous, previous.total == total, previous.last == last { return nil }
        previous = total.map { (last, $0) }
        return tally
    }

    /// A running total worth trusting: it states input and output, and is at
    /// least the usage it contains (one frozen at zero would make every equal
    /// call look like a repeat).
    private static func runningTotal(_ total: Usage?, containing last: Usage) -> Usage? {
        guard let total, let input = total.inputTokens, let output = total.outputTokens,
              input >= last.inputTokens ?? 0, output >= last.outputTokens ?? 0
        else { return nil }
        return total
    }
}
