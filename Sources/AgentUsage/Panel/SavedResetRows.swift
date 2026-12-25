import SwiftUI
import UsageCore

/// The limit resets an account has saved, under its limits: each kind with
/// how many and until when, that they can't be checked, or when they will be.
/// Nothing at all once a person turned them off and for a clear "none": before
/// the first answer a blank would say "none" too, and so it would while the
/// notice above still has to be read.
///
/// "Can't check" is said in the warning colour and names what a person can do,
/// because the reset they may have ends whether or not the app can see it. That
/// the vendor gives this account no list is an answer, and said in grey.
struct SavedResetRows: View {
    let status: SavedResetsStatus?
    /// "Look on Claude's usage page"
    let lookYourself: String?
    /// As with `CreditRows`: no rule in the stacked form.
    var divided = true
    var now = Date()
    /// A click opens the provider's own usage page.
    var onOpen: (() -> Void)?

    var body: some View {
        if status?.offReason == .notShown {
            if divided { Divider() }
            line("Saved resets", value: "not asked yet: see the notice", color: .secondary)
                .accessibilityElement(children: .combine)
        } else if let status, status.isShown(at: now) {
            if divided { Divider() }
            VStack(alignment: .leading, spacing: 6) {
                if status.waitLine(at: now) != nil {
                    // Its time can pass while the panel is open.
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        line(
                            "Saved resets", value: status.waitLine(at: context.date) ?? SavedResetsStatus.notChecked,
                            color: .secondary)
                    }
                } else if let problem = status.problem {
                    problemRow(problem, isKnown: !status.groups(at: now).isEmpty)
                } else {
                    ForEach(Array(status.groups(at: now).enumerated()), id: \.offset) { _, group in
                        row(group, asOf: status.asOfCaption)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onOpen?() }
            .pointerStyle(onOpen == nil ? .default : .link)
            .help(onOpen == nil ? "" : lookYourself ?? "")
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(onOpen == nil ? [] : .isLink)
            .accessibilityAction { onOpen?() }
        }
    }

    private func row(_ group: SavedResetGroup, asOf: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            line(group.caption, value: group.endsCaption ?? "")
            let detail = [group.detail, asOf.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." }]
                .compactMap(\.self).joined(separator: " ")
            if !detail.isEmpty { small(Text(verbatim: detail)) }
        }
    }

    private func problemRow(_ problem: SavedResetsProblem, isKnown: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            line("Saved resets", value: problem.caption, color: problem.isNoList ? .secondary : .orange)
            small(Text(verbatim: problem.detail))
            // Nobody can say there is none, so nobody does.
            if isKnown, let lastKnown = problem.lastKnown {
                small(Text(verbatim: lastKnown))
                if let link { small(link) }
            } else if problem.isNoList {
                if let link { small(link) }
            } else {
                small(link.map { Text("You may have one waiting. \($0)") } ?? Text("You may have one waiting."))
            }
        }
    }

    /// The whole block is the click target; this says so.
    private var link: Text? {
        guard onOpen != nil, let lookYourself else { return nil }
        return Text(verbatim: lookYourself).foregroundStyle(Color(nsColor: .linkColor))
    }

    private func line(_ label: String, value: String, color: Color = .primary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: label).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: value).font(.caption.monospacedDigit()).foregroundStyle(color)
        }
    }

    private func small(_ text: Text) -> some View {
        text.font(.caption2).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
