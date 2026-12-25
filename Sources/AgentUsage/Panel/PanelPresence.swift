import AppKit
import UsageCore

/// Whether the panel is on the screen in front of somebody. Its views never
/// leave the hierarchy, so none of them can tell. Asks macOS for nothing that
/// needs a permission: the panel's own window, and where the mouse is.
@MainActor
@Observable
final class PanelPresence {
    private(set) var isOpen = false
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var clickedAt: Date?
    /// One for each notice: another one has its own two seconds.
    @ObservationIgnored private var showings: [String: NoticeShowing] = [:]

    func opened(in window: NSWindow?, byClick: Bool) {
        self.window = window
        clickedAt = byClick ? Date() : nil
        showings = [:]
        isOpen = true
    }

    func closed() {
        isOpen = false
        window = nil
    }

    /// Asked every `NoticeShowing.step` while the notice is there. `isWhole`:
    /// none of it is cut off or covered.
    func hasShown(_ notice: String, isWhole: Bool) -> Bool {
        let isVisible = isOpen
            && window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
        return showings[notice, default: NoticeShowing(handAt: clickedAt)]
            .look(isWhole: isWhole && isVisible, pointer: NSEvent.mouseLocation, at: Date())
    }
}
