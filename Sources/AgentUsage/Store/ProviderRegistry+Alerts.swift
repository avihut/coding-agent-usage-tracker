import AppKit
import UsageCore

extension ProviderRegistry {
    /// The desk of this process. Only the app itself, running normally from
    /// its bundle, gets one that can send: a demo reads the live settings
    /// domain, a snapshot run lives for seconds beside the real app, and a
    /// bare binary has no notification center.
    static func makeAlertDesk(
        bundleID: String, isDemo: Bool, onOpen: @escaping @MainActor (String, String?) -> Void
    ) -> AlertDesk {
        guard !isDemo, !CommandLine.arguments.contains("--snapshot"),
              Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil
        else { return AlertDesk(pictured: false) }
        return AlertDesk(
            defaults: .standard,
            fileURL: StorageScope.rootSupportDirectory(bundleID: bundleID).appending(path: "alerts.json"),
            delivery: AlertSender(onOpen: onOpen))
    }

    /// Every shown account with the resets announced to it; nil before the
    /// first digest.
    private var alertAccounts: [AlertAccount]? {
        let listed = harnesses
        guard !listed.isEmpty else { return nil }
        return listed.filter(\.shown).flatMap { harness -> [AlertAccount] in
            let mine = profiles(ofHarness: harness.id).filter { $0.isEnrolled && $0.enabled }
            return mine.map { profile in
                let saved = savedResets(of: profile.key)
                return AlertAccount(
                    key: profile.key, providerID: harness.id, agentName: harness.agentName,
                    serviceName: harness.serviceName,
                    name: mine.count > 1 ? ProfileFacts.privateName(profile) : nil,
                    announced: harness.notices?.announcements(to: profile.key),
                    saved: saved, asksForSaved: asksForSaved(of: profile.key, status: saved),
                    unshown: unshownNotice(in: harness.notices, for: profile))
            }
        }
    }

    private func unshownNotice(in card: NoticesCard?, for profile: Profile) -> UnshownNotice? {
        guard let words = provider(for: profile).savedResets?.words else { return nil }
        return card?.unshownOwner(of: profile.key).map { UnshownNotice(owner: $0, words: words) }
    }

    /// From the digest the notices are read from: an account's own store takes
    /// it in at its own time, and the two would tell of different moments.
    private func savedResets(of key: String) -> SavedResetsStatus? {
        guard case .client(let feed) = role else { return store(for: key)?.savedResets }
        return feed.digest?.viewing(profile: key)?.engine.savedResets
    }

    /// Read from the switches themselves, so that "off" takes the reminders back
    /// at once and not at the next digest. Without anybody to look up, what the
    /// digest says; and without a word from it nothing is taken back.
    private func asksForSaved(of key: String, status: SavedResetsStatus?) -> Bool {
        let owners = [status?.owner].compactMap(\.self) + alerts.savedOwners(of: key)
        guard !owners.isEmpty else { return status?.stateValue != .off }
        let switches = SavedResetsSwitch(.standard)
        return owners.contains { switches.standing(of: $0).isOn }
    }

    /// The accounts the Alerts card speaks of.
    var resetWatches: [ResetWatch] {
        harnesses.filter(\.shown).flatMap { harness in
            profiles(ofHarness: harness.id)
                .filter { $0.isEnrolled && $0.enabled && provider(for: $0).savedResets != nil }
                .map {
                    let list = store(for: $0.key)?.savedResets
                    return ResetWatch(
                        name: ProfileFacts.privateName($0), isOn: asksForSaved(of: $0.key, status: list), list: list,
                        now: Date())
                }
        }
    }

    /// Called at launch, for every landing and when the host changes. The first
    /// call makes the desk, digest or not: a click that started the app is
    /// waiting for it.
    func lookForAlerts() {
        let desk = alerts
        // After a shutdown the last digest can list an offer that is over by
        // now. The next one is looked at when it lands.
        if case .client(let feed) = role, let digest = feed.digestStaleness,
           EngineHostBroker.heartbeatStale(
               generatedAt: digest.generatedAt, nextPollAt: digest.nextPollAt, now: Date()) { return }
        guard let accounts = alertAccounts else { return }
        Task { await desk.look(at: accounts) }
    }

    /// A click on an alert. The one about the notice leads to the notice; that
    /// it was shown is for the panel to say.
    func follow(alertOf harness: String, account: String?) {
        if let account { onShowPanel?(account) } else { openUsagePage(ofHarness: harness) }
    }

    /// The provider's own usage page, where a reset is used. Opening it is all
    /// this app ever does about one.
    private func openUsagePage(ofHarness id: String) {
        guard let url = providers.first(where: { $0.id == id })?.links.usageSettings else { return }
        NSWorkspace.shared.open(url)
    }
}
