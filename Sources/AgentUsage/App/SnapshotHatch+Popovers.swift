import AppKit
import SwiftUI
import UsageCore

@MainActor
extension AppDelegate {
    /// The popovers that grow while open, at the two heights the older look
    /// keeps their window between: the smallest, taken at no width at all, and
    /// the natural one. Where they differ the window may stay that much too
    /// short and cut the content off at both ends (docs/UI.md, "A POPOVER'S
    /// CONTENT"). Needs no window, so CI's macOS 15 job runs it with the
    /// pictures. Invented input only: no account's state can change the answer
    /// or leave the card out. Returns one line per popover that has the fault.
    static func popoverHeightFaults() -> [String] {
        // The last thing before the app quits: from here on the made-up model
        // must not take a slot in the saved colors.
        ModelPalette.isEphemeral = true
        let now = Date()
        // One of each kind of token: the cost view at its longest.
        let tally = TokenTally(input: 1000, output: 1000, cacheCreation: 2000, cacheRead: 9000, cacheCreation1h: 500)
        let row = ModelTokenUsage(model: "a-model", tally: tally)
        let meter = Meter(
            id: "popover-check", label: "Weekly", percent: 50, resetsAt: now.addingTimeInterval(3 * 86400),
            level: .normal, rank: 1, limitWindow: 7 * 86400)
        func card(_ timeline: [TokenSlot]) -> AnyView {
            AnyView(MeterHistoryView(
                meter: meter, samples: [], timeline: timeline, pricing: .bundled, prediction: nil,
                agentName: "agent", providerID: "popover-check"))
        }
        let popovers: [(name: String, view: AnyView)] = [
            ("the meter card", card([TokenSlot(t: now.addingTimeInterval(-60), model: row.model, tally: tally)])),
            ("the meter card without a table", card([])),
            ("the cost view", AnyView(CostMathView(row: row, rates: ModelRates(input: 1, output: 5)))),
            ("the cost view without a price", AnyView(CostMathView(row: row, rates: nil))),
        ]
        return popovers.compactMap { name, view in
            let host = NSHostingController(rootView: view)
            host.sizingOptions = .intrinsicContentSize
            let natural = host.view.intrinsicContentSize.height
            let smallest = host.sizeThatFits(in: .zero).height
            guard natural <= 0 || abs(natural - smallest) > 0.5 else { return nil }
            return "\(name) is \(Int(natural.rounded()))pt high, and its popover may stay at \(Int(smallest.rounded()))pt"
        }
    }
}
