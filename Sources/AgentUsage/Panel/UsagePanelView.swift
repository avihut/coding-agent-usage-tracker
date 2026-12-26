import SwiftUI
import UsageCore

struct UsagePanelView: View {
    /// The one thing handed in (0.96.0): the panel shows whichever account
    /// is focused and re-renders when that changes, so the status item no
    /// longer rebuilds it on every focus move. A provider switch still
    /// rebuilds — the catalog and accent statics change under it.
    var registry: ProviderRegistry
    /// Wired by StatusItemController: closes the panel, opens the window —
    /// optionally landed on one card (an account-found notice's
    /// click-through goes straight to Accounts).
    let onOpenSettings: (SettingsLanding?) -> Void
    /// Same shape for the Sessions window — of this account (a ProfileKey),
    /// or the focused one when nil.
    let onOpenSessions: (String?) -> Void
    /// The shortlist's click-through: opens the Sessions window landed on
    /// the clicked session — of the account that owns it (a merged Activity
    /// scope lists several accounts' sessions): `(session id, ProfileKey)`.
    let onOpenSession: (String, String) -> Void
    /// Whether somebody is looking; nil in a picture.
    var presence: PanelPresence?
    /// Coordinate space the row-frame preferences are measured in — the same
    /// view the shared popover attaches to, so its anchor rects line up.
    static let panelSpace = "usage-panel"
    static let width: CGFloat = 360
    static let margin: CGFloat = 14
    /// What a row has: the panel is wider by any scroll bar, never narrower.
    static let contentWidth = width - 2 * margin

    /// The one meter (by id) whose popover is up. A single popover(item:)
    /// hosted here presents it: per-row popover modifiers raced each other
    /// on switches — dismissing A while presenting B — and when the new
    /// presentation lost, SwiftUI wrote false back through the binding and
    /// nothing stayed open.
    @State private var openMeter: String?
    /// The meter (by id) the cursor is currently over, if any.
    @State private var hoveredMeter: String?
    @State private var hoveringPopover = false
    @State private var meterFrames: [String: CGRect] = [:]
    /// Clicking the red (budget-spent) reload button opens its explanation
    /// instead of refreshing.
    @State private var showRefreshBlocked = false
    /// The shortlist row under the cursor, if any.
    @State private var hoveredSession: String?
    /// Where the activity section is navigated to (paged window or drilled
    /// day); the Sessions strip below follows it.
    @State private var activityFocus: DateInterval?
    /// Where the status popover is anchored, if it's up — the footer dot or
    /// the incident banner. One popover, two attachment points, so the two
    /// entry points can never both present at once.
    @State private var statusAnchor: StatusAnchor?
    /// A reset notice's click-through: the meter card it opened and the
    /// moment to light there. Cleared when that popover closes, so a later
    /// row hover opens the same meter's card with nothing lit.
    @State private var litReset: (meter: String, at: Date)?
    /// Pointer inside the status popover or its dot; either keeps it open.
    @State private var hoveringStatus = false
    @State private var hoveringStatusDot = false
    /// A release the user chose not to hear about again — quiets the chip
    /// and menu item for exactly that version; the next one speaks.
    @AppStorage("updateSkippedVersion") private var skippedUpdateVersion = ""

    /// How several accounts are presented (decision D6). Absent from the
    /// panel entirely while one account shows.
    @AppStorage(PanelAccountForm.key) private var accountFormRaw = PanelAccountForm.standard.rawValue

    /// The status popover's two entry points (surfaces S1 and S4).
    enum StatusAnchor: String, Identifiable {
        case footer, banner
        var id: String { rawValue }
    }

    /// The focused account's face — every existing call site reads it.
    private var store: UsageStore { registry.focusedStore }

    // MARK: - Consumption scope

    /// Whose consumption the section counts — every agent by default,
    /// independent of focus; the registry keeps (and persists) the choice.
    private var activityScope: ConsumptionScope { registry.consumptionScope }

    /// Whose consumption the section shows. With one account there is no
    /// choice and it is the focused store, exactly as it always was.
    private var activityStores: [UsageStore] {
        let members = registry.consumptionMembers
        guard ConsumptionScope.showsMenu(members) else { return [store] }
        let stores = registry.consumptionStores(activityScope)
        return stores.isEmpty ? [store] : stores
    }

    /// What resets the Activity and Sessions subtree: the scope — never a
    /// focus change, which only moves whose LIMITS lead. With no scope menu
    /// the section is the focused account's, so focus it stays.
    private var activityScopeID: String {
        ConsumptionScope.showsMenu(registry.consumptionMembers)
            ? "scope:" + activityScope.rawValue : registry.focusedID
    }

    private var scopeMenu: ActivityScopeMenu? {
        let members = registry.consumptionMembers
        guard ConsumptionScope.showsMenu(members) else { return nil }
        return ActivityScopeMenu(
            options: ConsumptionScope.options(for: members),
            selection: activityScope,
            onSelect: { registry.setConsumptionScope($0) },
            entries: registry.scopeMenuEntries(members))
    }

    /// A new scope's accounts get the panel-open nudge too — never the
    /// focused store again (a second request inside the throttle's minute
    /// owes it a catch-up scan after the panel has closed).
    private func scanScopeStores() {
        for owner in activityStores where owner !== store { owner.scanActivity() }
    }

    private var accountForm: PanelAccountForm {
        PanelAccountForm(rawValue: accountFormRaw) ?? .standard
    }

    /// Meters listed per account, so the strip's selector steps aside.
    private var isStacked: Bool {
        accountForm == .stacked && registry.shownProfiles.count > 1
    }

    /// One row's identity in `openMeter` / `hoveredMeter` / the frame
    /// preferences. The focused-account forms keep the bare meter id — the
    /// pre-0.96 spelling — so nothing about a one-account panel changes.
    private func meterKey(_ meterID: String, profileID: String?) -> String {
        guard let profileID else { return meterID }
        return "\(profileID)|\(meterID)"
    }

    /// Which account and meter a key names.
    private func meterKeyParts(_ key: String) -> (profileID: String, meterID: String) {
        guard let separator = key.firstIndex(of: "|") else { return (registry.focusedID, key) }
        return (String(key[key.startIndex..<separator]), String(key[key.index(after: separator)...]))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Nothing is asked for before it was shown, so nothing
                    // may push it off the screen.
                    savedResetsNotices
                    // About the app, so above everything that is an account's.
                    if MoveToApplicationsNotice.isNeeded { MoveToApplicationsNotice() }
                    VStack(alignment: .leading, spacing: 12) {
                        AccountStrip(
                            registry: registry, form: accountForm,
                            onSetForm: { accountFormRaw = $0.rawValue },
                            onFocus: { registry.focus($0) },
                            onAuto: { registry.pin(nil) })
                            // Two fingers across the strip step through the
                            // accounts — the heatmap pager's gesture and its
                            // sign convention (fingers left = the next one).
                            // Attached here, not inside the strip: an
                            // NSViewRepresentable in that view would render as
                            // a placeholder in every headless snapshot.
                            .background(HorizontalSwipeCatcher(
                                enabled: registry.shownProfiles.count > 1 && accountForm != .stacked
                            ) { direction in
                                if let next = AccountStrip.step(
                                    direction, in: registry.shownProfiles, focusedID: registry.focusedID)
                                {
                                    registry.focus(next)
                                }
                            })
                        noticesSection
                        serviceStatusSection
                        errorBlock
                        content
                        statusRow
                    }
                    // Switching accounts crossfades the limits (the drill
                    // idiom) — a fresh subtree, so nothing of the previous
                    // account's meters or hover state lingers.
                    .id(isStacked ? "stacked" : registry.focusedID)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.16), value: registry.focusedID)
                    // Consumption answers to its own scope: a focus change
                    // leaves the chart, its page, drill and lens alone; a
                    // scope change crossfades it fresh.
                    VStack(alignment: .leading, spacing: 12) {
                        Divider()
                        activityProvenance
                        activitySection
                        sessionsSection
                    }
                    .id(activityScopeID)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.16), value: activityScopeID)
                }
                .padding(.horizontal, Self.margin)
                .padding(.top, 14)
                .padding(.bottom, 10)
                // Exactly the width on offer, even around a row too wide for
                // it: what the scroll view keeps for itself is the bar.
                .frame(minWidth: 0, maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { content in
                    max(0, (content.bounds(of: .scrollView)?.width ?? 0) - content.size.width)
                } action: { scrollBarWidth = $0 }
            }
            .scrollPosition($scrollPosition)
            // The panel keeps its place while it is closed. Whoever opens it to
            // a notice that still has to be shown finds it on the screen.
            .onChange(of: presence?.isOpen) { _, isOpen in
                let isOwed = registry.pendingNotices?.items.contains { $0.isAboutSavedResetsOn && !$0.seen }
                if isOpen == true, isOwed == true { scrollPosition.scrollTo(edge: .top) }
            }
            // Content that fits must feel static — no rubber-band stretch
            // on a panel that has nothing to scroll.
            .scrollBounceBehavior(.basedOnSize)
            // The footer lives OUTSIDE the scroll: the version and its
            // buttons stay put at any scroll position.
            footer
        }
        // Wide enough that the breakdown grid never truncates model names.
        .frame(width: Self.width + scrollBarWidth)
        // On a tall enough screen the ScrollView's ideal height IS the
        // content height, so nothing changes; past the cap the popover
        // stops growing and the content scrolls instead of clipping.
        .frame(maxHeight: maxPanelHeight)
        // On the wrapper, outside the scrolled content: anchor rects stay
        // in visible coordinates, so the meter popover points at the row
        // where it currently sits on screen.
        .coordinateSpace(name: Self.panelSpace)
        .onPreferenceChange(MeterFramePreference.self) { meterFrames = $0 }
        .popover(
            item: openSelection, attachmentAnchor: openAnchor, arrowEdge: .trailing
) { selection in
            let owner = registry.store(for: selection.profileID) ?? store
            MeterHistoryView(
                meter: selection.meter, samples: owner.samples,
                timeline: owner.tokenTimeline, pricing: owner.pricing,
                prediction: owner.predictions[selection.meter.label],
                overshoot: owner.forecastOvershoots[selection.meter.label],
                outcomes: owner.windowOutcomes,
                agentName: owner.provider.agentName,
                // Per ACCOUNT, not per provider: two accounts' popovers
                // remember their own span and frame (identical to the old
                // key for the default profile, so nothing resets).
                providerID: owner.profile.scopeKey,
                // Explicit, not an environment: this popover is hoisted onto
                // the panel's wrapper, outside the section whose card it is.
                style: owner.style,
                accountTitle: accountTitle(for: owner),
                asOfCaption: owner.asOfCaption(),
                highlightReset: litReset?.meter == selection.key ? litReset?.at : nil,
                outages: owner.outages,
                onOpenOutage: openOutage)
                .onHover { inside in
                    hoveringPopover = inside
                    if !inside { scheduleHideIfLeft() }
                }
        }
        .popover(item: $statusAnchor, attachmentAnchor: statusAttachment, arrowEdge: .bottom) { _ in
            if let card = store.serviceStatus {
                ServiceStatusPopover(card: card)
                    // Hover-pinned (surface S2): the pointer resting anywhere
                    // inside keeps it up, so a user can read an incident
                    // without racing a dismissal.
                    .onHover { inside in
                        hoveringStatus = inside
                        if !inside { scheduleStatusHideIfLeft() }
                    }
            }
        }
        .onAppear { store.scanActivity() }
        // The panel's own state names rows and moments of ONE account;
        // none of it survives a switch (`.id` resets the subtree, not the
        // state declared here).
        .onChange(of: registry.focusedID) { _, _ in
            openMeter = nil
            hoveredMeter = nil
            statusAnchor = nil
            litReset = nil
            meterFrames = [:]
            store.scanActivity()
        }
        // The navigated span and the hovered row name moments of the
        // section's accounts; they go with a scope change, not with focus.
        .onChange(of: activityScopeID) { _, _ in
            activityFocus = nil
            hoveredSession = nil
            scanScopeStores()
        }
        // Re-sync the login-item mirror between panel sessions: the user
        // can flip registration in Settings or System Settings while the
        // panel sits closed-but-alive (onAppear won't fire again).
        .onReceive(NotificationCenter.default.publisher(for: .panelDidClose)) { _ in
            LoginItemState.shared.refresh()
        }
    }

    /// What a permanent scroll bar (a mouse, or System Settings) takes from the
    /// content on a screen too short for it. The panel grows by that much, so
    /// the content keeps the width every row is laid out for. Measured, never
    /// asked of `NSScroller.preferredScrollerStyle`: on a Mac with no trackpad
    /// that says "floating" at launch and corrects itself after the layout.
    @State private var scrollBarWidth: CGFloat = 0
    @State private var scrollPosition = ScrollPosition()

    /// The tallest the panel may grow on the screen it's on, with a little
    /// air; beyond it the content scrolls. Screens the panel has always fit
    /// on never hit the cap.
    private var maxPanelHeight: CGFloat {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return 900 }
        return screen.visibleFrame.height - 24
    }

    /// The shared popover's item. Resolving through the live snapshot keeps
    /// the content current across refreshes (Meter.id is positional and
    /// stable), and a meter vanishing from the API dismisses cleanly.
    private var openSelection: Binding<MeterSelection?> {
        Binding(
            get: {
                guard let openMeter else { return nil }
                let parts = meterKeyParts(openMeter)
                guard let owner = registry.store(for: parts.profileID) ?? registry.store(for: registry.focusedID),
                      let meter = owner.state.snapshot?.meters.first(where: { $0.id == parts.meterID })
                else { return nil }
                return MeterSelection(key: openMeter, profileID: parts.profileID, meter: meter)
            },
            set: { selection in
                // Two popovers hosted on one view race each other exactly as
                // the per-row modifiers did (see this view's opening note) —
                // presenting one while the other is up loses, and SwiftUI
                // writes the failure back through the binding. They are
                // mutually exclusive here so the second one always wins.
                if selection != nil { statusAnchor = nil }
                if selection == nil { litReset = nil }
                openMeter = selection?.key
            })
    }

    /// Which account's meter the shared popover is showing. Keyed by the
    /// row key, so the stacked form's two "Session (5h)" rows are distinct
    /// items and switching between them re-presents rather than no-ops.
    struct MeterSelection: Identifiable, Equatable {
        let key: String
        let profileID: String
        let meter: Meter
        var id: String { key }
    }

    private var openAnchor: PopoverAttachmentAnchor {
        if let openMeter, let frame = meterFrames[openMeter] {
            return .rect(.rect(frame))
        }
        return .rect(.bounds)
    }

    /// Whose card the popover is — shown only once more than one account
    /// shows, so a one-account popover is unchanged.
    private func accountTitle(for owner: UsageStore) -> MeterHistoryView.AccountTitle? {
        guard registry.shownProfiles.count > 1 else { return nil }
        return MeterHistoryView.AccountTitle(
            monogram: registry.monogram(for: owner.profile),
            label: registry.label(for: owner.profile),
            standing: owner.accountLabel, standingBlocks: owner.isBlocked)
    }

    /// The leave grace: close only once the cursor has settled on neither a
    /// meter row nor the popover — travelling between them never drops it.
    private func scheduleHideIfLeft() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            if hoveredMeter == nil && !hoveringPopover { openMeter = nil }
        }
    }

    /// The status popover hangs off whichever surface opened it: the footer
    /// dot's measured frame, or the banner (panel bounds — it spans the top).
    private var statusAttachment: PopoverAttachmentAnchor {
        if statusAnchor == .footer, let frame = meterFrames[Self.statusDotFrameKey] {
            return .rect(.rect(frame))
        }
        return .rect(.bounds)
    }

    /// Frame key for the footer dot, parked in the same preference dictionary
    /// the meter rows use — one measurement channel for the whole panel.
    static let statusDotFrameKey = "service-status-dot"

    /// The status popover's own leave grace, mirroring the meter popover's:
    /// travelling from the dot into the popover must never drop it (S2).
    private func scheduleStatusHideIfLeft() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            if !hoveringStatus && !hoveringStatusDot { statusAnchor = nil }
        }
    }

    /// Pending notifications (v0.93.0) — absent entirely when nothing is
    /// pending. A running outage's row here IS the incident banner with a
    /// lifecycle (same rail, same message, a running clock, no ×), so the
    /// banner below yields to it rather than saying the same thing twice.
    @ViewBuilder private var noticesSection: some View {
        // Every SHOWN harness's pending notices, not just the focused one's:
        // what the list shows is exactly what "Dismiss all" dismisses, and
        // each row's rail wears its own vendor's accent.
        if let card = registry.pendingNotices, !card.otherItems.isEmpty {
            NoticesSection(
                card: card, style: store.style,
                styleForNotice: { notice in
                    registry.stores[registry.harnessOfNotice(notice.id)].map(\.style)
                        ?? registry.providers
                            .first { $0.id == registry.harnessOfNotice(notice.id) }
                            .map(HarnessStyle.init) ?? store.style
                },
                onDismiss: { id in withAnimation { store.dismissNotice(id: id) } },
                onDismissAll: { withAnimation { store.dismissAllNotices() } },
                canOpen: { notice in
                    self.provider(ofNotice: notice).noticeDestination(for: notice) != nil
                },
                onOpen: openNotice)
        }
    }

    @ViewBuilder private var savedResetsNotices: some View {
        let order = registry.shownProfiles.map(\.key)
        let notices = registry.pendingNotices?.savedResetsNotices(inOrderOf: order) ?? []
        ForEach(notices.flatMap { $0.parts() }) { notice in
            SavedResetsNoticeView(
                notice: notice,
                style: registry.provider(ofNotice: notice.accounts[0].id).map(HarnessStyle.init) ?? store.style,
                presence: presence, isCovered: openMeter != nil || statusAnchor != nil || showRefreshBlocked,
                label: { account in
                    account.profile.flatMap { registry.record(for: $0) }.map { registry.label(for: $0) }
                        ?? "This account"
                },
                onShown: { registry.noticesShown($0) },
                onTurnOff: { owners in withAnimation { registry.turnOffSavedResets(owners: owners) } },
                onOK: { notice in withAnimation { registry.acknowledge(notice) } })
        }
    }

    /// Which vendor a listed notice belongs to — its click-through is that
    /// provider's call, never the focused one's.
    private func provider(ofNotice notice: NoticeCard) -> any UsageProvider {
        registry.provider(ofNotice: notice.id) ?? store.provider
    }

    /// A click on a notice goes where the provider says: an official record
    /// on the web (the incident's report), or — for events the vendor keeps
    /// no record of, like a limit reset — the meter card that saw it, lit at
    /// the moment. The card hangs off the meter the notice names, falling
    /// back to the weekly meter; an event the vendor emptied every meter
    /// for is the weekly story either way.
    private func openNotice(_ notice: NoticeCard) {
        guard let destination = provider(ofNotice: notice).noticeDestination(for: notice)
        else { return }
        switch destination {
        case .web(let url):
            NSWorkspace.shared.open(url)
        case .meterHistory(let label, let at):
            guard let meters = store.state.snapshot?.meters else { return }
            let meter = meters.first { $0.label == label }
                ?? meters.first { $0.rank == 1 }
                ?? meters.first { $0.rank > 0 }
                ?? meters.first
            guard let meter else { return }
            statusAnchor = nil
            litReset = (meter.id, at)
            openMeter = meter.id
        case .accounts:
            onOpenSettings(.accounts)
        }
    }

    /// A click on an outage nub in any chart: the incident's report, where
    /// the provider says one exists — the same rule the notice row follows.
    private func openOutage(_ span: OutageSpan) {
        guard let url = store.provider.outageDestination(url: span.url) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Whether a pending notice already carries the running incident — then
    /// the incident banner stays out (the notice row owns that surface, as
    /// it owns the menu bar capsule).
    private var incidentShownAsNotice: Bool {
        store.notices?.items.contains { $0.ownsMenuBarSurface } ?? false
    }

    private func toggleStatusFromBanner() {
        openMeter = nil
        statusAnchor = statusAnchor == .banner ? nil : .banner
    }

    /// The incident section (surface S4) — absent entirely when healthy, so
    /// a green day costs the panel no space at all. Maintenance stays out by
    /// design (decision D2): the footer dot carries it. Yields to the
    /// Notifications section's ongoing row when one exists.
    @ViewBuilder private var serviceStatusSection: some View {
        if let card = store.serviceStatus, card.hasIncident, !incidentShownAsNotice {
            ServiceStatusBanner(card: card, onTap: toggleStatusFromBanner)
        }
    }

    /// The footer's dot (surface S1) plus its click target. Present whenever
    /// a card exists; nil card renders nothing, because absent is not healthy.
    @ViewBuilder private var serviceStatusControl: some View {
        if let card = store.serviceStatus {
            Button {
                openMeter = nil
                statusAnchor = statusAnchor == .footer ? nil : .footer
            } label: {
                ServiceStatusDot(indicator: card.indicatorValue)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { inside in
                hoveringStatusDot = inside
                if !inside { scheduleStatusHideIfLeft() }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: MeterFramePreference.self,
                        value: [
                            Self.statusDotFrameKey:
                                proxy.frame(in: .named(Self.panelSpace))
                        ])
                }
            )
            .help(ServiceStatusStyle.headline(card))
        }
    }

    /// Failures lead the panel: with no title row above them anymore, an
    /// error and its hint are the first thing the eye lands on — the
    /// FOCUSED account's, whose meters follow. The stacked form lists every
    /// account, so each says its own under its heading instead; one banner
    /// over all of them named nobody (2026-12-03, user-reported: a lapsed
    /// work account's "Sign-in expired" sat above the personal account).
    @ViewBuilder private var errorBlock: some View {
        if !isStacked { AccountErrorLines(store: store) }
    }

    /// Pipeline state right under the meters it describes — fetch time,
    /// next-poll countdown, budget gauge — with the plan label flushed to
    /// the opposite end.
    ///
    /// D9 (2026-08-25, user-directed): once a SECOND identity has ever been
    /// observed, the row splits into two baseline-aligned lines — left
    /// column pipeline time, right column identity, the plan tucked under
    /// the email it belongs to ("who / on what plan"). The full email gets
    /// a whole line; the bottom tier recedes to caption2·tertiary so the
    /// block reads as structure, not two dense lines. Single-account
    /// machines keep the original single line forever — the extra line is
    /// paid exactly when the information exists.
    @ViewBuilder private var statusRow: some View {
        if store.state.snapshot != nil || store.nextRefreshAt != nil {
            if let presence = store.accountPresence, presence.distinctAccounts >= 2 {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            (statusLeadText(now: context.date) ?? Text(""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            // Display-only with the full identity one hover
                            // away — the plan below keeps its disguised
                            // link, and two adjacent invisible links with
                            // different destinations would be a trap.
                            Text(presence.current?.label ?? "signed out")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(accountHelp(presence))
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            (statusDetailText(now: context.date) ?? Text(""))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Spacer(minLength: 12)
                            planLabel(font: .caption2, style: .tertiary)
                        }
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        statusLine(now: context.date)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    planLabel(font: .caption, style: .secondary)
                }
            }
        }
    }

    /// A working link dressed as a plain caption: Link's tint shouted over
    /// the header, so the hand cursor and help tag carry the affordance
    /// instead of color. Providers without an upgrade page get the caption,
    /// no link. Font and tier vary with the row's D9 shape.
    @ViewBuilder private func planLabel(font: Font, style: some ShapeStyle) -> some View {
        // "Pro Lite plan · as of Wed 20:13" while the reading is old: the
        // plan is last known, never current.
        if let plan = store.planLabel() {
            if let upgrade = store.provider.links.planUpgrade {
                Button {
                    NSWorkspace.shared.open(upgrade)
                } label: {
                    Text(plan)
                        .font(font)
                        .foregroundStyle(style)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Choose your plan on \(upgrade.host() ?? store.provider.serviceName)")
            } else {
                Text(plan)
                    .font(font)
                    .foregroundStyle(style)
            }
        }
    }

    /// The full identity, one hover away: name · email · org · since. The
    /// plan is already the next line down, so it isn't repeated here.
    private func accountHelp(_ presence: AccountPresenceCard) -> String {
        guard let account = presence.current else {
            return "No account is signed in right now."
        }
        var parts: [String] = []
        if let name = account.displayName { parts.append(name) }
        parts.append(account.email ?? account.label)
        if let org = account.organizationName { parts.append(org) }
        if let since = presence.since {
            parts.append("since \(UsageFormatting.updatedStamp(since, now: Date()))")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var content: some View {
        if isStacked {
            ForEach(registry.shownProfiles, id: \.key) { profile in
                if let owner = registry.store(for: profile.key) {
                    accountHeader(profile, owner: owner, focused: profile.key == registry.focusedID)
                    AccountErrorLines(store: owner)
                    meterList(owner, profileID: profile.key)
                }
            }
        } else {
            meterList(store, profileID: nil)
        }
    }

    /// The stacked form's per-account heading: whose meters follow, and —
    /// while the account can't be used — what lapsed.
    private func accountHeader(_ profile: Profile, owner: UsageStore, focused: Bool) -> some View {
        HStack(spacing: 6) {
            // The strip's own rule: a lone account wears its agent's mark
            // and name, one of several its letter and label.
            if registry.isLoneInHarness(profile) {
                HarnessTile(
                    style: HarnessStyle(registry.provider(for: profile)), focused: focused, size: 15)
            } else {
                MonogramTile(monogram: registry.monogram(for: profile), focused: focused, size: 15)
            }
            AccountRowTitle(registry: registry, profile: profile, focused: true)
                .opacity(focused ? 1 : 0.7)
            if let label = owner.accountLabel {
                AccountStandingChip(label: label, blocking: owner.isBlocked)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture { registry.focus(profile.key) }
    }

    @ViewBuilder private func meterList(_ owner: UsageStore, profileID: String?) -> some View {
        switch owner.state {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading…").font(.callout).foregroundStyle(.secondary)
            }
        case .live(let snapshot), .cached(let snapshot, _):
            PromotionRows(
                promotions: owner.promotions,
                onOpen: owner.provider.links.usageSettings.map { url in { NSWorkspace.shared.open(url) } })
            ForEach(snapshot.meters) { meter in
                MeterRow(
                    meter: meter,
                    stale: owner.readsStale(),
                    asOfCaption: owner.asOfCaption(),
                    blockedCaption: owner.isBlocked ? owner.blockedCaption() : nil,
                    prediction: owner.predictions[meter.label],
                    overshoot: owner.forecastOvershoots[meter.label],
                    key: meterKey(meter.id, profileID: profileID),
                    openMeter: $openMeter,
                    hoveredMeter: $hoveredMeter,
                    onLeave: scheduleHideIfLeft)
            }
            if snapshot.meters.isEmpty {
                Text("No limits reported").font(.callout).foregroundStyle(.secondary)
            }
            SavedResetRows(
                status: owner.savedResets,
                lookYourself: owner.provider.savedResets?.words.lookYourself,
                divided: profileID == nil,
                onOpen: owner.provider.links.usageSettings.map { url in { NSWorkspace.shared.open(url) } })
            CreditRows(snapshot: snapshot, divided: profileID == nil)
        case .unavailable:
            EmptyView() // the account's error lines already say why
        }
    }

    /// Pinned below the scroll area (v0.56.0): its divider runs full-bleed
    /// as the bar's structural edge, and the row carries its own padding —
    /// the scrolled content's 14pt inset no longer wraps it.
    @ViewBuilder private var footer: some View {
        Divider()
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(AppIdentity.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("v\(AppIdentity.version)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                updateControl
            }
            Spacer()
            Button {
                // A red button is soft-disabled: the click surfaces WHY
                // instead of spending a request that risks the lockout the
                // color warns about. Hover already tells; click insists.
                if !store.isLocalProvider, store.apiBudget(now: Date()).fraction >= 1 {
                    showRefreshBlocked = true
                } else {
                    store.refresh(.manual)
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .foregroundStyle(refreshPressureStyle)
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .help(refreshHelp)
            .popover(isPresented: $showRefreshBlocked, arrowEdge: .bottom) {
                Text(refreshHelp)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 220)
                    .padding(10)
            }

            if let usageSettings = store.provider.links.usageSettings {
                Link(destination: usageSettings) {
                    Image(systemName: "arrow.up.right.square")
                }
                .help("Open \(usageSettings.host() ?? store.provider.serviceName) usage settings")
            }

            serviceStatusControl

            Menu {
                Picker("Refresh when active", selection: SettingsBindings.interval(store)) {
                    ForEach(
                        SettingsBindings.menuIntervalChoices(current: store.activeInterval),
                        id: \.self
                    ) { seconds in
                        Text(UsageFormatting.duration(seconds)).tag(seconds)
                    }
                }
                // No Metering picker since 0.101.0: every detected harness is
                // metered at once, and whether one is DISPLAYED is a switch in
                // Settings → General, not a choice of which to read.
                Toggle("Launch at login", isOn: SettingsBindings.launchAtLogin())
                Divider()
                if let update = visibleUpdate {
                    if store.canSelfInstall(update) {
                        Button("Update to \(update.latestVersion)…") {
                            AppUpdater.shared.resetFailure()
                            AppUpdater.shared.install(update)
                        }
                        .disabled(AppUpdater.shared.isBusy)
                    } else {
                        // Homebrew's copy and a checkout's aren't the app's
                        // to swap; the Settings card carries the how.
                        Button("Version \(update.latestVersion) available…") {
                            onOpenSettings(nil)
                        }
                    }
                }
                if store.providesSessions {
                    Button("Sessions…") { onOpenSessions(nil) }
                        .keyboardShortcut("1", modifiers: .command)
                }
                Button("Settings…") { onOpenSettings(nil) }
                    .keyboardShortcut(",", modifiers: .command)
                Button("Quit \(AppIdentity.displayName)") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            // .button + borderless renders the bare icon; the default menu
            // style wraps it in a bordered pull-down pill.
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    /// The update chip's card, or nil while there is nothing to whisper
    /// about: no card, nothing newer, a release this copy can't have (one
    /// without the app), a version the user skipped, or a
    /// release this build already IS (the daemon lags one relaunch behind
    /// right after an update, and its card must not re-offer it).
    private var visibleUpdate: AppUpdateCard? {
        guard let card = store.appUpdate, card.updateAvailable, store.offers(card),
              card.latestVersion != AppIdentity.version,
              card.latestVersion != skippedUpdateVersion
        else { return nil }
        return card
    }

    /// As quiet as an update can get: a small accent arrow riding beside
    /// the version label it would change. On a self-installing channel one
    /// click runs the whole install — spinner while it runs, amber with the
    /// reason on hover after a failure, clicking again retries. On a
    /// channel that only informs (Homebrew, a source checkout) the same arrow opens
    /// Settings, where the card says how updating works here.
    @ViewBuilder private var updateControl: some View {
        if let update = visibleUpdate {
            if store.canSelfInstall(update) {
                installUpdateControl(update)
            } else {
                Button {
                    onOpenSettings(nil)
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption)
                        .foregroundStyle(store.style.accentColor)
                }
                .buttonStyle(.borderless)
                .help("Version \(update.latestVersion) is available — click for how to update")
            }
        }
    }

    @ViewBuilder private func installUpdateControl(_ update: AppUpdateCard) -> some View {
        let updater = AppUpdater.shared
        switch updater.phase {
            case .downloading, .installing, .relaunching:
                ProgressView()
                    .controlSize(.mini)
                    .help("Updating to \(update.latestVersion)…")
            case .failed(let message):
                Button {
                    updater.resetFailure()
                    updater.install(update)
                } label: {
                    Image(systemName: "exclamationmark.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.borderless)
                .help("\(message) Click to try again.")
            case .idle:
                Button {
                    updater.install(update)
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption)
                        .foregroundStyle(store.style.accentColor)
                }
                .buttonStyle(.borderless)
                .help("Version \(update.latestVersion) is available — one click installs and relaunches")
        }
    }

    /// The last few interactive sessions, one quiet line each — a shortcut
    /// into the Sessions browser. Background runs stay out of the strip;
    /// "Show more" covers them and anything past the cap. While the activity
    /// section is navigated (paged window or drilled day) the strip follows
    /// it, labels the span, and states emptiness rather than vanishing.
    @ViewBuilder private var sessionsSection: some View {
        let shortlist = sessionShortlist
        if shortlist.provides,
           !shortlist.rows.isEmpty || shortlist.hasMore || activityFocus != nil {
            let marked = Set(activityStores.map(\.provider.id)).count > 1
            // Once per owner per pass — the palette walks every session.
            let colors = Dictionary(
                activityStores.map { ($0.profile.key, shortlistColors(of: $0, marked: marked)) },
                uniquingKeysWith: { first, _ in first })
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Sessions")
                        .font(.caption.bold())
                    if let focus = activityFocus {
                        Spacer(minLength: 8)
                        Text(Self.focusLabel(focus))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, 2)
                if shortlist.rows.isEmpty {
                    // Before the first scan, "none" would be a claim nobody
                    // has checked.
                    Text(activityStores.contains { $0.activityStatus?.isScanning ?? false }
                        ? "Scanning…" : "No sessions in this period")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 2)
                }
                ForEach(shortlist.rows) { owned in
                    shortlistRow(owned, colors: colors[owned.owner] ?? [:], marked: marked)
                }
                if shortlist.hasMore {
                    Button {
                        onOpenSessions(shortlist.moreOwner)
                    } label: {
                        Text("Show more…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .padding(.top, 2)
                }
            }
        }
    }

    /// The meter the audit surfaces read at this rank (0 session, 1 weekly):
    /// its label keys the samples/ledger; a meter without a known window
    /// length can't place cliffs, so it offers no audit.
    private func auditMeter(rank: Int, of owner: UsageStore) -> AuditMeterInfo? {
        guard let meter = owner.state.snapshot?.meters.first(where: { $0.rank == rank }),
              let window = meter.limitWindow
        else { return nil }
        return AuditMeterInfo(label: meter.label, window: window)
    }

    /// "Aug 5" for a drilled day, "Jul 27 – Aug 2" for a paged window — the
    /// heatmap's own range vocabulary.
    private static func focusLabel(_ interval: DateInterval) -> String {
        let calendar = Calendar.current
        let firstDay = calendar.startOfDay(for: interval.start)
        // The interval is half-open; its last DAY sits just before the end.
        let lastDay = calendar.startOfDay(for: interval.end.addingTimeInterval(-1))
        if firstDay == lastDay { return focusFormatter.string(from: firstDay) }
        return "\(focusFormatter.string(from: firstDay)) – \(focusFormatter.string(from: lastDay))"
    }

    private static let focusFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    /// The strip's rows for the section's scope: one account's shortlist as
    /// it always was, or every in-scope account's sessions merged newest
    /// first, each row carrying its owner.
    /// `moreOwner` is whose Sessions window "Show more…" opens: the one
    /// account's, or under a merged scope the account of the newest session
    /// the strip hides.
    private var sessionShortlist: (
        rows: [OwnedSession], hasMore: Bool, provides: Bool, moreOwner: String?
    ) {
        let stores = activityStores
        if stores.count <= 1 {
            let owner = stores.first ?? store
            let shortlist = SessionShortlist.build(owner.sessions, in: activityFocus)
            return (shortlist.rows.map { OwnedSession(owner: owner.profile.key, session: $0) },
                    shortlist.hasMore, owner.providesSessions, owner.profile.key)
        }
        let providing = stores.filter(\.providesSessions)
        let merged = ConsumptionMerge.sessions(
            providing.map { (owner: $0.profile.key, sessions: $0.sessions) }, in: activityFocus)
        return (merged.rows, merged.hasMore, !providing.isEmpty,
                merged.nextOwner ?? providing.first?.profile.key)
    }

    /// The same palette input as the sessions window — the union over every
    /// session's models — so a model's dot color matches across surfaces.
    /// Beside other agents' rows, the agent's own tones instead, matching
    /// the merged chart above.
    private func shortlistColors(of owner: UsageStore, marked: Bool) -> [String: Color] {
        var models: Set<String> = []
        for session in owner.sessions { models.formUnion(session.models.keys) }
        return marked
            ? ModelPalette.agentShades(for: models.sorted(), style: owner.style)
            : ModelPalette.assignment(for: models.sorted(), style: owner.style)
    }

    /// One shortlist entry: the sidebar's full session card, wrapped in the
    /// panel's hover/click chrome — priced, colored and labeled by the
    /// account that owns it.
    private func shortlistRow(
        _ owned: OwnedSession, colors: [String: Color], marked: Bool
    ) -> some View {
        let owner = registry.store(for: owned.owner) ?? store
        let session = owned.session
        return SessionRow(
            session: session,
            cost: SessionsView.cost(of: session, pricing: owner.pricing),
            colors: colors,
            // Same auto-show rule as the sidebar (D4).
            accounts: (owner.accountPresence?.distinctAccounts ?? 0) >= 2
                ? owner.sessionAccountLabels(session) : nil,
            mark: marked ? (owner.style, owner.provider.agentName) : nil)
            .padding(.horizontal, Self.sessionRowInset)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(hoveredSession == owned.id ? 0.07 : 0)))
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    hoveredSession = owned.id
                } else if hoveredSession == owned.id {
                    hoveredSession = nil
                }
            }
            .pointerStyle(.link)
            .onTapGesture { onOpenSession(session.id, owned.owner) }
            // The card's padding is the highlight's room, not an inset: taken
            // back, the glyph, title and cost sit on the panel's content
            // edges and the highlight bleeds into the margin.
            .padding(.horizontal, -Self.sessionRowInset)
    }

    private static let sessionRowInset: CGFloat = 6

    /// The Activity section for the scope: one account's section as it
    /// always was (narrowed to an account, or the only one there is), or the
    /// merged reading of several — no per-account limit readings there.
    /// Which accounts in scope are still scanning, or showing a cached scan.
    private var provenanceEntries: [ActivityProvenanceCaption.Entry] {
        let stores = activityStores
        // The agent's name, unless two accounts of one agent are in scope.
        let sharesAgent = Set(stores.map(\.provider.id)).count < stores.count
        return stores.compactMap { owner in
            guard let status = owner.activityStatus, status.state != .scanned else { return nil }
            return ActivityProvenanceCaption.Entry(
                name: sharesAgent ? registry.label(for: owner.profile) : owner.provider.agentName,
                status: status)
        }
    }

    @ViewBuilder private var activityProvenance: some View {
        let entries = provenanceEntries
        if !entries.isEmpty { ActivityProvenanceCaption(entries: entries) }
    }

    @ViewBuilder private var activitySection: some View {
        let stores = activityStores
        if stores.count > 1 {
            let input = registry.consumptionInput(for: stores)
            HeatmapView(
                activity: input.days, pricing: input.pricing,
                weeklyProfile: nil,
                agentName: stores[0].provider.agentName,
                style: stores[0].style,
                focus: $activityFocus,
                samples: [], timeline: [], sessions: [], windowOutcomes: [],
                sessionAuditMeter: nil, weeklyAuditMeter: nil,
                consumption: input, scopeMenu: scopeMenu,
                scanning: stores.allSatisfy { $0.activityStatus?.isScanning == true })
        } else {
            let owner = stores.first ?? store
            HeatmapView(
                activity: owner.activity, pricing: owner.pricing,
                weeklyProfile: owner.weeklyProfile,
                weeklyOnlyEverFull: owner.weeklyOnlyEverFull,
                agentName: owner.provider.agentName,
                style: owner.style,
                focus: $activityFocus,
                samples: owner.samples,
                timeline: owner.tokenTimeline,
                sessions: owner.sessions,
                windowOutcomes: owner.windowOutcomes,
                outages: owner.outages,
                onOpenOutage: { span in
                    if let url = owner.provider.outageDestination(url: span.url) {
                        NSWorkspace.shared.open(url)
                    }
                },
                sessionAuditMeter: auditMeter(rank: 0, of: owner),
                weeklyAuditMeter: auditMeter(rank: 1, of: owner),
                scopeMenu: scopeMenu,
                scanning: owner.activityStatus?.isScanning == true)
        }
    }

    /// The freshness stamp alone — the two-line row's top-left cell.
    private func statusLeadText(now: Date) -> Text? {
        guard let fetchedAt = store.state.snapshot?.fetchedAt else { return nil }
        // Day-aware: a local provider's data is only as fresh as the
        // agent's last session, and a bare clock time would lie about
        // a days-old stamp.
        let stamp = UsageFormatting.updatedStamp(fetchedAt, now: now)
        // The stale badge lives here now that there's no header for it.
        // A retrying wait keeps the reading's own stamp: those numbers
        // are as new as they were, nothing was served from a cache.
        if store.state.isStale, store.state.error?.isRetrying != true {
            return Text("cached \(stamp)").foregroundStyle(.orange)
        }
        // An OLD reading (`ReadingAge`) is never "Updated": it is the last
        // thing known, as of when it was read.
        if let caption = store.asOfCaption(at: now) { return Text(caption) }
        return Text("Updated \(stamp)")
    }

    /// The operational tick-tock — countdown, idle multiplier, budget
    /// gauge — the two-line row's bottom-left cell.
    private func statusDetailText(now: Date) -> Text? {
        var parts: [Text] = []
        if store.engineLiveness == .busy {
            // Alive and late (2026-11-21): the host holds its lease but
            // hasn't published in a while — a countdown would be overdue
            // and "offline" untrue. The stamp beside this keeps the age.
            parts.append(Text("Engine busy — updating…").foregroundStyle(.orange))
        } else if let next = store.nextRefreshAt {
            parts.append(Text(UsageFormatting.countdownText(to: next, now: now)))
        }
        // Why "next in 20m" instead of 5: quiet decayed the cadence. Activity
        // (or usage moving) snaps it back — worth a word of transparency.
        let pace = store.paceMultiplier(now: now)
        if pace > 1 { parts.append(Text("idle ×\(pace)")) }
        // Surface the API budget only once it's half spent — quiet otherwise.
        // Local providers have no budget: nothing is requested from anyone.
        if !store.isLocalProvider {
            let budget = store.apiBudget(now: now)
            if budget.fraction >= 0.5 { parts.append(Text("API \(budget.used)/\(budget.ceiling)h")) }
        }
        guard var line = parts.first else { return nil }
        for part in parts.dropFirst() { line = line + Text(" · ") + part }
        return line
    }

    /// The single-line form: stamp and detail joined, as before D9.
    private func statusLine(now: Date) -> Text {
        let parts = [statusLeadText(now: now), statusDetailText(now: now)]
            .compactMap { $0 }
        guard var line = parts.first else { return Text("") }
        for part in parts.dropFirst() { line = line + Text(" · ") + part }
        return line
    }

    /// Orange once the hour's requests reach 80% of the estimated budget,
    /// red at or past it — the warning lives on the button that spends it.
    private var refreshPressureStyle: AnyShapeStyle {
        guard !store.isLocalProvider else { return AnyShapeStyle(.tint) }
        let fraction = store.apiBudget(now: Date()).fraction
        if fraction >= 1 { return AnyShapeStyle(.red) }
        if fraction >= 0.8 { return AnyShapeStyle(.orange) }
        return AnyShapeStyle(.tint)
    }

    /// Tiered with `refreshPressureStyle` — whatever color the button
    /// wears, hovering it says why.
    private var refreshHelp: String {
        if store.isLocalProvider {
            return "Refresh now — re-reads \(store.provider.agentName)'s local session files"
        }
        let budget = store.apiBudget(now: Date())
        if budget.fraction >= 1 {
            return "This hour's ~\(budget.ceiling)-request API budget is spent"
                + " (\(budget.used) used) — refreshing now risks a rate-limit"
                + " lockout. The gauge clears as requests age out of the hour."
        }
        if budget.fraction >= 0.8 {
            return "Refresh now — \(budget.used) of ~\(budget.ceiling) hourly"
                + " API requests used; nearing the budget, another poll may"
                + " trip the rate limit"
        }
        return "Refresh now (at most once per 3 minutes)"
    }

}

/// Rows report their frames (in UsagePanelView.panelSpace) so the shared
/// popover can anchor to whichever row is open.
struct MeterFramePreference: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}
