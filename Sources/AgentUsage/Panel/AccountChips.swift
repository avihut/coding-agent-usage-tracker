import AppKit
import SwiftUI
import UsageCore

/// The strip's chips when their names have no room at one width each: every
/// chip as wide as its own name, and names cut only where that is still too
/// wide. The control is AppKit's because a SwiftUI segmented picker tells
/// VoiceOver exactly what it draws, which here would be the cut name.
struct AccountChips: NSViewRepresentable {
    /// Each account's whole name and its key.
    let options: [(label: String, value: String)]
    let selection: String
    let onSelect: (String) -> Void
    /// The room there is for the line.
    let width: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.trackingMode = .selectOne
        control.controlSize = .mini // and `.controlSize(.mini)` where it is used
        control.font = .systemFont(ofSize: NSFont.systemFontSize(for: .mini))
        control.segmentDistribution = .fillProportionally
        control.target = context.coordinator
        control.action = #selector(Coordinator.picked(_:))
        control.cell?.setAccessibilityLabel("Account")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.chips = self
        let names = options.map(\.label)
        if context.coordinator.drawn != names {
            context.coordinator.drawn = names
            draw(names, on: control)
        }
        control.selectedSegment = options.firstIndex { $0.value == selection } ?? -1
    }

    /// Never wider than the room, or the whole panel is pushed off its edges:
    /// with more accounts than even the shortest cuts have room for, the
    /// line loses its ends instead.
    func sizeThatFits(
        _ proposal: ProposedViewSize, nsView control: NSSegmentedControl, context: Context
    ) -> CGSize? {
        let size = control.intrinsicContentSize
        return CGSize(width: min(size.width, width), height: size.height)
    }

    /// The control has the last word on what fits: what it adds around a
    /// name, and how it rounds, differs from one macOS look to the next.
    private func draw(_ names: [String], on control: NSSegmentedControl) {
        let font = control.font ?? .systemFont(ofSize: NSFont.systemFontSize(for: .mini))
        func textWidth(_ text: String) -> Double {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        control.segmentCount = names.count
        /// Puts these labels on the chips and says how wide that is.
        func show(_ labels: [String]) -> Double {
            for (index, label) in labels.enumerated() { control.setLabel(label, forSegment: index) }
            return control.intrinsicContentSize.width
        }
        var labels = NameShortening.fit(names, room: 0, width: textWidth)
        let least = show(labels)
        if least < width {
            // A point more a chip than the control seems to leave the text,
            // then down to what really fits.
            var room = width - least + labels.map(textWidth).reduce(0, +) + Double(names.count)
            repeat {
                labels = NameShortening.fit(names, room: room, width: textWidth)
                room -= 1
            } while show(labels) > width
        }
        let spoken = control.cell?.accessibilityChildren() ?? []
        for (index, name) in names.enumerated() {
            control.setToolTip(labels[index] == name ? nil : name, forSegment: index)
            if spoken.indices.contains(index) {
                (spoken[index] as? any NSAccessibilityProtocol)?.setAccessibilityLabel(name)
            }
        }
    }

    @MainActor final class Coordinator: NSObject {
        var chips: AccountChips?
        var drawn: [String] = []

        /// The chip already picked counts too, as in the picker this stands
        /// in for: a click on the account that activity chose pins it.
        @objc func picked(_ control: NSSegmentedControl) {
            guard let chips, chips.options.indices.contains(control.selectedSegment) else { return }
            chips.onSelect(chips.options[control.selectedSegment].value)
        }
    }
}
