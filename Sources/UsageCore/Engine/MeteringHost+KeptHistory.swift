import Foundation

extension MeteringHost {
    var dormantHistories: [KeptTokenHistoryStore] {
        enrolledProfiles
            .filter { $0.enabled && dormant.contains($0.key) }
            .map { KeptTokenHistoryStore(directory: profileDirectory($0)) }
    }

    /// A dormant account has no engine, so no scan of its own takes the
    /// expired minutes of its deleted transcripts off the disk — and an
    /// account goes dormant well before they expire. The host does it, on
    /// the reprobe it already runs, once a day. An account turned off is not
    /// metered and is left alone (docs/PRIVACY.md says so).
    func expireDormantHistories(now: Date) {
        let day = KeptTokenHistoryStore.expiryDay(of: now)
        guard dormantExpiryDay != day else { return }
        dormantExpiryDay = day
        let stores = dormantHistories
        guard !stores.isEmpty else { return }
        Task.detached(priority: EngineWork.heavy) {
            for store in stores { store.expire(now: now) }
        }
    }
}
