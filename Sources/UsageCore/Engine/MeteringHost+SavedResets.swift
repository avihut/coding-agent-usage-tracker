import Foundation

/// What a person's look at the notice about saved resets does, and their "off"
/// from a face that can't write settings (spec §10).
extension MeteringHost {
    /// A face showed these notices to somebody, whole. The only way there is
    /// from "not shown" to being asked for without a person's own click, so
    /// everything is checked again here: the notice is there, and it is about
    /// who is signed in now. It counts once the date is written and can be read
    /// back. False when one of them doesn't count.
    @discardableResult
    public func noticesShown(_ ids: [String], now: Date = Date()) -> Bool {
        let switches = SavedResetsSwitch(defaults)
        var allCount = !ids.isEmpty
        for id in ids {
            let routed = NoticeRouting.split(id)
            guard let services = serviceRegistry[routed.providerID],
                  let notice = services.notices.ledger.notice(id: routed.id),
                  notice.isAboutSavedResetsOn, notice.isPending, let owner = notice.owner,
                  isSignedIn(owner, to: services, now: now), switches.noteShown(owner, at: now)
            else {
                allCount = false
                continue
            }
            services.notices.mutate { $0.update(id: routed.id) { $0.seenAt = $0.seenAt ?? now } }
        }
        reconcileSavedResets(now: now)
        return allCount
    }

    /// A person's "off", for a sign-in this host knows.
    public func turnOffSavedResets(owner: String, now: Date = Date()) -> Bool {
        let isKnown = serviceRegistry.all.values.contains { services in
            isSignedIn(owner, to: services, now: now)
                || services.notices.notices.contains { $0.owner == owner && $0.isAboutSavedResetsOn }
        }
        guard isKnown else { return false }
        let switches = SavedResetsSwitch(defaults)
        switches.turnOff(owner, now: now)
        reconcileSavedResets(now: now)
        return switches.standing(of: owner) == .turnedOff
    }

    private func isSignedIn(_ owner: String, to services: ProviderServices, now: Date) -> Bool {
        engines.values.contains { engine in
            guard engine.services === services, engine.provider.savedResets != nil else { return false }
            engine.observeAccountIdentity(now: now)
            return engine.savedResetsSignIn == owner
        }
    }
}
