import SwiftUI
import UsageCore

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, menuBar, accounts, usage, apiCost

    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .menuBar: "Menu bar"
        case .accounts: "Accounts"
        case .usage: "Usage"
        case .apiCost: "API Cost"
        }
    }
    var icon: String {
        switch self {
        case .general: "gearshape"
        case .menuBar: "menubar.rectangle"
        case .accounts: "person.2"
        case .usage: "chart.xyaxis.line"
        case .apiCost: "dollarsign.circle"
        }
    }
}

/// The settings window: sidebar navigation on the left, one pane on the
/// right — general behavior, and the API-cost page (where the pricing data
/// comes from, how the estimate is computed, and a what-if playground).
struct SettingsView: View {
    var registry: ProviderRegistry
    var navigator: SettingsNavigator

    @State private var section: SettingsSection?

    /// The focused account's face — the panes read one account at a time,
    /// the way the panel does.
    private var store: UsageStore { registry.focusedStore }

    /// Every section, always: Accounts lists every metered harness's
    /// accounts (0.101.0 — it used to vanish for a one-home harness).
    private var sections: [SettingsSection] { SettingsSection.allCases }

    init(
        registry: ProviderRegistry, navigator: SettingsNavigator,
        initialSection: SettingsSection = .general
    ) {
        self.registry = registry
        self.navigator = navigator
        _section = State(initialValue: initialSection)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                ForEach(sections) { item in
                    Label(item.title, systemImage: item.icon).tag(item)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 150, ideal: 170, max: 220)
        } detail: {
            switch section ?? .general {
            case .general:
                GeneralSettingsPane(store: store, registry: registry) {
                    navigator.request(section: .accounts, landing: .accounts)
                }
            case .menuBar: MenuBarSettingsPane(registry: registry)
            case .accounts: AccountsSettingsPane(registry: registry, navigator: navigator)
            case .usage: UsageSettingsPane(store: store)
            case .apiCost: CostSettingsPane(store: store, registry: registry)
            }
        }
        // A request landing while the window is already open retargets it
        // (the consume-once idiom: the pane takes the landing from here).
        .onChange(of: navigator.requestedSection) { _, requested in
            if let requested = navigator.consumeSection() { section = requested }
            _ = requested
        }
        // A settings window's sidebar is permanent — no collapse toggle.
        .toolbar(removing: .sidebarToggle)
        .frame(minWidth: 760, minHeight: 600)
    }
}
