import AppKit
import SwiftUI
import UsageCore

/// Owns raw NSStatusItems instead of MenuBarExtra. The menu bar's ink
/// follows the WALLPAPER, not the app's appearance: the system hands each
/// status button the appearance it inks its own items by, and the item is
/// drawn for that ground (`StatusItemRenderer.Ground`) and redrawn when it
/// flips — a wallpaper change, a Space with another picture.
///
/// NSResponder subclass so it can own the buttons' tracking areas: hovering
/// an account's cell shows that account's usage graph popover, iStat-style;
/// clicking a cell focuses that account and toggles the main panel.
///
/// Several accounts (0.96.0): ONE grouped item carries every cell under one
/// provider glyph — and an account that asked for its own item (0.97.0)
/// gets its own `NSStatusItem` (its own `autosaveName`, so ⌘-drag ordering
/// and removal work per account, and removal persists as "don't show this
/// one in the bar"). With one account the model, the item and the drawing
/// are exactly what they were before profiles existed.
@MainActor
final class StatusItemController: NSResponder {
    /// One menu bar item and what was last drawn in it.
    final class Item {
        /// Nil = the grouped item carrying every cell.
        let profileID: String?
        let statusItem: NSStatusItem
        var model: StatusItemRenderer.Model?
        var rects: [StatusItemRenderer.CellRect] = []
        /// The ground the image was drawn for — part of "what was last
        /// drawn", beside the model.
        var ground: StatusItemRenderer.Ground?
        var visibility: NSKeyValueObservation?
        var appearance: NSKeyValueObservation?

        init(profileID: String?, statusItem: NSStatusItem) {
            self.profileID = profileID
            self.statusItem = statusItem
        }
    }

    let registry: ProviderRegistry
    var items: [Item] = []
    let popover = NSPopover()
    let hoverPopover = NSPopover()
    /// Whether somebody has the panel in front of them, for the one notice that
    /// has to be shown before anything is asked.
    private let presence = PanelPresence()
    var hoverTask: Task<Void, Never>?
    /// The cell the pointer is over (nil id = that harness's mark), as of
    /// the last mouse event — what the dwell task reads when it fires.
    var hoverTarget: (item: Item, profileID: String?, harnessID: String)?
    private var outsideClickMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var defaultsObserver: NSObjectProtocol?
    private var settingsController: SettingsWindowController?
    private var sessionsController: SessionsWindowController?
    /// The store each hosted window and the panel were built for — a focus
    /// change rebuilds the panel, and re-opening a window rebuilds it.
    private var panelStore: UsageStore
    private var settingsStore: UsageStore?
    private var sessionsStore: UsageStore?
    /// A deferrable provider switch (daily auto re-detection) parked while
    /// the panel is open; applied the moment it closes.
    private var pendingStore: UsageStore?
    private var observationGeneration = 0
    /// Set while items are being torn down and rebuilt, so the visibility
    /// KVO doesn't read our own removals as the user hiding an account.
    private var isRebuildingItems = false
    private var prefs = MenuBarPreferences.current()
    /// Armed while a cell shows a countdown (0.98.0): one shot to the next
    /// minute boundary, when the text changes; idle otherwise.
    private var clock: Timer?

    /// The account the panel, the windows and the ⋯ menu answer for.
    var store: UsageStore { registry.focusedStore }

    init(registry: ProviderRegistry) {
        self.registry = registry
        self.panelStore = registry.focusedStore
        super.init()

        popover.contentViewController = makePanelHost()
        popover.behavior = .transient
        popover.delegate = self

        hoverPopover.behavior = .applicationDefined
        hoverPopover.animates = false

        registry.onActiveChange = { [weak self] newStore, deferrable in
            guard let self else { return }
            if deferrable, self.popover.isShown {
                self.pendingStore = newStore
            } else {
                self.adopt(newStore)
            }
        }
        registry.onProfilesChange = { [weak self] in self?.render() }
        registry.onShowPanel = { [weak self] account in self?.showPanel(at: account, byClick: true) }

        // The bar-wide preferences are plain @AppStorage in Settings; the
        // bar has to notice them change. Cheap: `render` skips an identical
        // model.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.prefs != MenuBarPreferences.current() else { return }
                self.prefs = MenuBarPreferences.current()
                self.render()
            }
        }

        observeState()
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not instantiated from a nib")
    }

    // No deinit: the controller is owned by the app delegate for the whole
    // process lifetime, so its observers never outlive it — and a
    // nonisolated deinit can't touch main-actor state under strict
    // concurrency anyway.

    /// The panel follows the registry's focus on its own, so this is built
    /// once per PROVIDER, not per focus change.
    private func makePanelHost() -> NSHostingController<UsagePanelView> {
        panelStore = registry.focusedStore
        let host = NSHostingController(
            rootView: UsagePanelView(
                registry: registry,
                onOpenSettings: { [weak self] landing in
                    self?.showSettings(pane: .accounts, landing: landing)
                },
                onOpenSessions: { [weak self] owner in
                    self?.showSessions(in: owner)
                },
                onOpenSession: { [weak self] id, owner in
                    self?.showSessions(selecting: id, in: owner)
                },
                presence: presence))
        host.sizingOptions = .preferredContentSize
        return host
    }

    /// Re-binds every surface to a new focused store — a focus change or a
    /// provider switch. The registry retires faces (a face's engine is the
    /// host's, its client reader its own) and already installed the new
    /// provider's model catalog before calling here, so the rebuilt views
    /// name models correctly. A mere focus change keeps open windows as
    /// they are: they show the account the person opened them for, and
    /// re-opening them rebuilds for whoever is focused then.
    private func adopt(_ newStore: UsageStore) {
        guard newStore !== panelStore else { return }
        let providerChanged = newStore.provider.id != panelStore.provider.id
        panelStore = newStore
        hoverTask?.cancel()
        if hoverPopover.isShown { hoverPopover.performClose(nil) }
        if providerChanged {
            if popover.isShown { popover.performClose(nil) }
            settingsController?.close()
            settingsController = nil
            settingsStore = nil
            // Close before nil — never dealloc a visible NSWindow.
            sessionsController?.close()
            sessionsController = nil
            sessionsStore = nil
            popover.contentViewController = makePanelHost()
        }
        observeState()
        render()
    }

    /// Tracking is one-shot and re-arms itself; the generation guard keeps
    /// a stale registration (a retired store's last change landing after an
    /// adopt) from re-arming twice.
    private func observeState() {
        observationGeneration += 1
        let generation = observationGeneration
        let observed = registry.focusedStore
        withObservationTracking {
            _ = registry.menuBarCells
            _ = registry.focusedID
            _ = registry.shownProfiles.map(\.key)
            _ = observed.state
            _ = observed.predictions
            _ = observed.serviceStatus
            _ = observed.notices
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationGeneration == generation else { return }
                self.render()
                self.observeState()
            }
        }
    }

    // MARK: - Items

    /// What the bar should show right now — built by the one builder the
    /// Settings preview also draws from, split into one model per item.
    private func render() {
        let model = MenuBarModelBuilder.model(registry: registry, prefs: prefs)
        let height = NSStatusBar.system.thickness
        let itemModels = StatusItemRenderer.itemModels(for: model)
        // The shared item is always in the list, even when nothing is drawn
        // in it (every account took its own): it is never created twice in a
        // process, so it is never removed either — it hides instead.
        let wanted = itemModels.map(\.profileID)
        let kept = wanted.contains(nil) ? wanted : [nil] + wanted
        if items.map(\.profileID) != kept { reconcileItems(for: kept) }
        if let shared = items.first(where: { $0.profileID == nil }) {
            shared.statusItem.isVisible = wanted.contains(nil)
        }
        for (item, drawn) in zip(items.filter { wanted.contains($0.profileID) }, itemModels) {
            let ground = ground(of: item)
            guard item.model != drawn.model || item.ground != ground else { continue }
            item.model = drawn.model
            item.ground = ground
            item.rects = StatusItemRenderer.cellRects(for: drawn.model, height: height)
            draw(StatusItemRenderer.image(for: drawn.model, height: height, ground: ground), in: item)
        }
        armClock(if: StatusItemRenderer.hasCountdown(model))
    }

    /// A countdown's text moves once a minute; so does the model, whose
    /// `now` is floored to the minute — the tick re-renders, and the
    /// identical-model skip above keeps everything else still.
    private func armClock(if counting: Bool) {
        clock?.invalidate()
        clock = nil
        guard counting else { return }
        let next = StatusItemRenderer.Model.minute(Date()).addingTimeInterval(60.5)
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.render() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    /// The bar under this item, as the system reads it: the button's own
    /// effective appearance, which AppKit sets from the wallpaper behind
    /// the item. `--fake-bar <light|dark>` overrides it — the other ground
    /// can't be summoned on a Mac whose wallpaper is what it is.
    private func ground(of item: Item) -> StatusItemRenderer.Ground {
        if let forced = Self.forcedGround { return forced }
        guard let button = item.statusItem.button else { return .dark }
        return StatusItemRenderer.Ground(button.effectiveAppearance)
    }

    private static let forcedGround: StatusItemRenderer.Ground? = {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--fake-bar"), arguments.indices.contains(flag + 1)
        else { return nil }
        return arguments[flag + 1] == "light" ? .light : .dark
    }()

    /// Drawn as literal pixels, not attributedTitle: the bars, dots and
    /// badges are filled geometry no attributed string can carry. The
    /// pixels are the palette resolved for the item's ground.
    private func draw(_ image: NSImage, in item: Item) {
        guard let button = item.statusItem.button else { return }
        button.image = image
        button.attributedTitle = NSAttributedString()
        button.imagePosition = .imageOnly
    }

    /// Adds and removes items to match `wanted` WITHOUT touching the ones
    /// that stay — above all the shared item, which is created once per
    /// process and never again (v0.97.2, user-reported blank bar): a
    /// status item's identity is its autosave name, and the shared one
    /// carries AppKit's auto-generated first name that every launch since
    /// 0.1 has used. Tearing it down and creating it afresh handed the bar
    /// a NEW item, which a menu bar manager (Bartender) filed under its
    /// policy for new items — hidden — and remembered. Its caller therefore
    /// always keeps nil in the list; an unwanted shared item is hidden by
    /// `isVisible`, never removed (0.101.0: with harness groups, "every cell
    /// took its own item" is a state a two-vendor bar reaches easily).
    private func reconcileItems(for wanted: [String?]) {
        isRebuildingItems = true
        defer { isRebuildingItems = false }
        var kept: [String?: Item] = [:]
        for item in items {
            if wanted.contains(item.profileID) {
                kept[item.profileID] = item
            } else {
                item.visibility = nil
                item.appearance = nil
                NSStatusBar.system.removeStatusItem(item.statusItem)
            }
        }
        items = wanted.map { profileID in
            if let existing = kept[profileID] { return existing }
            let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            // A persisted "removed" state (a ⌘-drag off the bar) must not
            // keep an account the person just asked to show off the bar.
            statusItem.isVisible = true
            let item = Item(profileID: profileID, statusItem: statusItem)
            if let profileID {
                // Per-account items are the user's to arrange and to remove;
                // a removal is the same fact as the Settings toggle.
                statusItem.autosaveName = "profile.\(profileID)"
                statusItem.behavior = .removalAllowed
                // The observation's callback is nonisolated: read the new
                // value (a Bool) out of the change, never the item itself.
                item.visibility = statusItem.observe(\.isVisible, options: [.new]) { [weak self] _, change in
                    let visible = change.newValue ?? true
                    Task { @MainActor [weak self] in
                        guard let self, !self.isRebuildingItems, !visible else { return }
                        self.registry.setShowInMenuBar(id: profileID, shown: false)
                    }
                }
            }
            if let button = statusItem.button {
                // The wallpaper under the bar changed sides: redraw in the
                // other ink. The callback is nonisolated and reads nothing —
                // `render` asks the button itself.
                item.appearance = button.observe(\.effectiveAppearance) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.render() }
                }
                button.target = self
                button.action = #selector(togglePopover(_:))
                button.addTrackingArea(NSTrackingArea(
                    rect: .zero,
                    options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                    owner: self, userInfo: nil))
            }
            return item
        }
    }

    // MARK: - Main panel

    /// A click on a cell focuses that account and opens the panel on it; a
    /// click on the account already shown closes the panel, the way the one
    /// item has always toggled.
    @objc private func togglePopover(_ sender: Any?) {
        hoverTask?.cancel()
        if hoverPopover.isShown { hoverPopover.performClose(nil) }
        let clicked = NSApp.currentEvent.flatMap { target(for: $0) }
        // A click on a harness's mark focuses that harness's own account.
        let clickedID = clicked.flatMap { account($0.profileID, inHarness: $0.harnessID) }
        logClick(clicked: clicked.map { ($0.profileID, $0.harnessID) }, resolved: clickedID)
        if popover.isShown {
            if let clickedID, clickedID != registry.focusedID {
                registry.focus(clickedID)
                return
            }
            popover.performClose(sender)
            return
        }
        if let clickedID, clickedID != registry.focusedID { registry.focus(clickedID) }
        let button = (clicked?.item ?? items.first)?.statusItem.button
        guard let button else { return }
        openPanel(from: button, byClick: true)
    }

    /// `--click-log <file>`: how a bar click resolved, one line each. The
    /// status item can't be scripted and this app's OSLog lines never
    /// surface in `log show`, so a click that lands wrong leaves no trace
    /// otherwise. Inert without the flag.
    private func logClick(clicked: (profileID: String?, harnessID: String)?, resolved: String?) {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--click-log"), arguments.indices.contains(flag + 1)
        else { return }
        let event = NSApp.currentEvent
        let regions = items.map { item -> String in
            let button = item.statusItem.button
            let point = event.flatMap { e in button.map { $0.convert(pointerLocation(for: e, in: $0), from: nil) } }
            let reported = event.flatMap { e in button?.convert(e.locationInWindow, from: nil) }
            let sameWindow = button?.window === event?.window
            let rects = item.rects.map {
                "\($0.profileID ?? "glyph"):\($0.harnessID)[\(Int($0.rect.minX))…\(Int($0.rect.maxX))]"
            }.joined(separator: " ")
            return "item(\(item.profileID ?? "shared")) window=\(sameWindow) point=\(point.map { "\(Int($0.x)),\(Int($0.y))" } ?? "nil")"
                + " eventSaid=\(reported.map { "\(Int($0.x)),\(Int($0.y))" } ?? "nil") bounds=\(Int(button?.bounds.width ?? -1)) image=\(Int(button?.image?.size.width ?? -1)) rects=\(rects)"
        }.joined(separator: " | ")
        let line = "\(Date()) event=\(event.map { String(describing: $0.type.rawValue) } ?? "nil")"
            + " clicked=\(clicked.map { "\($0.profileID ?? "glyph")@\($0.harnessID)" } ?? "nil")"
            + " resolved=\(resolved ?? "nil") focusedBefore=\(registry.focusedID) panelShown=\(popover.isShown)"
            + " stores=\(registry.shownProfiles.map(\.key)) :: \(regions)\n"
        let url = URL(fileURLWithPath: arguments[flag + 1])
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private func openPanel(from button: NSStatusBarButton, byClick: Bool) {
        let store = registry.focusedStore
        store.scanActivity()
        // The Activity section counts its scope's accounts, not only the
        // focused one: nudge each once (every store's own throttle rations
        // it; asking the focused store twice would owe it a catch-up scan).
        for other in registry.consumptionStores(registry.consumptionScope) where other !== store {
            other.scanActivity()
        }
        // A window opening on an aging status card asks for a fresh one
        // (decision D6). Fire-and-forget, and rationed by the feed's own
        // cache window — this is here rather than in the panel's
        // `onAppear` because the hosting view never leaves the hierarchy,
        // so onAppear fires exactly once per app run.
        store.pokeServiceStatus()
        // Focus stays put while the panel is open: an account starting to
        // write must not swap the panel out from under the pointer.
        registry.holdFocus(true)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        markNoticesSeen(onlyMenuBarSurfaces: false)
        // Cooperative activation usually leaves this app inactive, and a
        // non-key window consumes the first click just to focus itself —
        // SwiftUI tap targets (day drill-down, meter rows) then need two
        // clicks, while NSControl-backed pickers (acceptsFirstMouse)
        // mask the problem. Claiming key at show makes first clicks land.
        let window = popover.contentViewController?.view.window
        window?.makeKey()
        presence.opened(in: window, byClick: byClick)
        beginDismissMonitoring()
    }

    /// Opens the main panel if it isn't showing — the `--panel` launch
    /// hatch's entry point: synthetic AX clicks on the status item proved
    /// unreliable, and the popover never registers in AXWindows anyway. With a
    /// person's click elsewhere it opens at the account that click was about.
    func showPanel(at account: String? = nil, byClick: Bool = false) {
        if let account, account != registry.focusedID { registry.focus(account) }
        let own = items.first { $0.profileID != nil && $0.profileID == account }
        guard !popover.isShown, let button = (own ?? items.first)?.statusItem.button else { return }
        openPanel(from: button, byClick: byClick)
    }

    /// Opens the settings window; also the `--settings` launch hatch, since
    /// the ⋯ menu itself can't be scripted for verification. `pane` only
    /// matters on the first show (the hatch always launches fresh).
    func showSettings(pane: SettingsSection = .general, landing: SettingsLanding? = nil) {
        if popover.isShown { popover.performClose(nil) }
        let store = registry.focusedStore
        if settingsController == nil || settingsStore !== store {
            settingsController?.close()
            settingsController = SettingsWindowController(store: store, registry: registry)
            settingsStore = store
        }
        settingsController?.show(pane: pane, landing: landing)
    }

    /// Opens the Sessions window; also the `--sessions` launch hatch. A
    /// session id (the panel shortlist's click) lands the sidebar on it, in
    /// the window of the account that owns it — a merged Activity scope
    /// lists several accounts' sessions. No owner = the focused account.
    func showSessions(selecting sessionID: String? = nil, in owner: String? = nil) {
        if popover.isShown { popover.performClose(nil) }
        let store = owner.flatMap { registry.store(for: $0) } ?? registry.focusedStore
        if sessionsController == nil || sessionsStore !== store {
            sessionsController?.close()
            sessionsController = SessionsWindowController(store: store, registry: registry)
            sessionsStore = store
        }
        sessionsController?.show(selecting: sessionID)
    }

    // MARK: - Outside-interaction dismissal

    // .transient alone can't dismiss the panel in an LSUIElement app: it
    // closes on app deactivation, but cooperative activation (macOS 14+)
    // means NSApp.activate() often leaves this app inactive, so clicking
    // another app never produces the deactivation. Global monitors only see
    // events delivered to *other* apps — clicks and scrolls inside the
    // panel never reach them — so any hit means "the user went elsewhere".

    private func beginDismissMonitoring() {
        endDismissMonitoring()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] _ in
            Task { @MainActor in self?.dismissPanel() }
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.dismissPanel() }
        }
    }

    private func endDismissMonitoring() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        if let resignActiveObserver { NotificationCenter.default.removeObserver(resignActiveObserver) }
        resignActiveObserver = nil
    }

    private func dismissPanel() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }
}

extension StatusItemController: NSPopoverDelegate {
    // Runs on every close path — toggle, Esc, transient, or our monitors —
    // so the monitors never outlive the panel.
    func popoverDidClose(_ notification: Notification) {
        endDismissMonitoring()
        presence.closed()
        // The click's focus is forgotten and activity rules again; a switch
        // decided while the panel was open lands now.
        registry.holdFocus(false)
        NotificationCenter.default.post(name: .panelDidClose, object: nil)
        if let pendingStore {
            self.pendingStore = nil
            adopt(pendingStore)
        }
    }
}

/// The hover popover's content: the meter history, with the incident banner
/// stacked above it while something is wrong (surface S5). A tiny wrapper
/// type rather than an inline `AnyView` so the hosting controller keeps a
/// concrete root view and its `preferredContentSize` sizing still works.
///
/// The CARD sets the width; the banner is pinned to the plot's and wraps
/// inside it. That sizing takes the content's ideal size, and a Text's ideal
/// width is its whole string on one line — unpinned, a 400-character incident
/// update stretched the card across the screen (v0.99.2, user-reported).
struct HoverPopoverContent: View {
    let card: ServiceStatusCard?
    let history: MeterHistoryView

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let card {
                ServiceStatusBanner(card: card, compact: true)
                    .frame(width: MeterHistoryView.chartWidth)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
            }
            history
        }
    }
}

extension Notification.Name {
    /// Posted whenever the main panel closes, on every close path. The
    /// panel's hosting controller is created once and its view never leaves
    /// the hierarchy on close, so SwiftUI `.onDisappear` never fires in
    /// there — views with per-show state listen for this instead.
    static let panelDidClose = Notification.Name("panelDidClose")
}
