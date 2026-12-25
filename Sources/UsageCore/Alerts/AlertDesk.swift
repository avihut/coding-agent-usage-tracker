import Foundation
import Observation

public enum AlertPermission: Sendable, Equatable {
    /// Not read yet, or this process has no way to send.
    case unknown
    case notAsked
    case allowed
    case refused
}

/// What talks to macOS. The app has the only real one (`AlertSender`; a lint
/// rule holds that), the tests a recording one.
@MainActor
public protocol AlertDelivery: AnyObject {
    /// Reads the answer; never shows the prompt.
    func permission() async -> AlertPermission
    /// Shows macOS's prompt, the first time. Only `AlertDesk.setOn` calls it.
    func ask() async -> AlertPermission
    func post(_ alert: Alert) async throws
    /// Our alerts in Notification Center, by id.
    func delivered() async -> Set<String>
    func withdraw(_ ids: Set<String>)
}

/// Switch, memory and delivery around the rule (`ResetAlerts`). It lives in
/// the app's process and nowhere else: the engine only publishes what it
/// knows, so a change of host can't tell anything twice.
@MainActor
@Observable
public final class AlertDesk {
    public static let onKey = "alertsOn"

    /// The person's wish. It stands when macOS says no, so allowing it later
    /// in System Settings is enough.
    public private(set) var isOn: Bool
    public private(set) var permission: AlertPermission

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let delivery: (any AlertDelivery)?
    @ObservationIgnored private var memory = AlertMemory()
    /// Nil before the first look: nobody is known yet, which is not "nobody".
    @ObservationIgnored private var accounts: [AlertAccount]?
    /// The alerts that were last allowed to stay, so that Notification Center
    /// is asked only when that changed.
    @ObservationIgnored private var standing: Set<String>?
    @ObservationIgnored private var isTelling = false
    @ObservationIgnored private var hasMore = false

    public init(defaults: UserDefaults, fileURL: URL, delivery: any AlertDelivery) {
        self.defaults = defaults
        self.fileURL = fileURL
        self.delivery = delivery
        isOn = defaults.bool(forKey: Self.onKey)
        permission = .unknown
        // Missing or broken: told again rather than swallowed.
        if let data = try? Data(contentsOf: fileURL),
           let known = try? JSONDecoder().decode(AlertMemory.self, from: data) {
            memory = known
        }
    }

    /// A picture of the card: reads no setting, writes nothing, sends nothing.
    /// What a demo, a snapshot and an unbundled run get.
    public init(pictured isOn: Bool, permission: AlertPermission = .unknown) {
        defaults = nil
        fileURL = nil
        delivery = nil
        self.isOn = isOn
        self.permission = permission
    }

    /// Turning it on is the ONE place macOS's prompt can come from (§10).
    public func setOn(_ on: Bool) async {
        guard let delivery else { return }
        isOn = on
        defaults?.set(on, forKey: Self.onKey)
        if on { permission = await delivery.ask() }
        await tell()
    }

    /// The answer can change in System Settings while the app runs.
    public func readPermission() async {
        guard let delivery else { return }
        permission = await delivery.permission()
        await tell()
    }

    /// Every shown account, at every new digest. Call it only with a digest in
    /// hand: the alerts of an account that is missing here are taken back.
    public func look(at accounts: [AlertAccount], now: Date = Date()) async {
        self.accounts = accounts
        // Off or refused too: an offer that ends meanwhile has still ended.
        let known = memory
        memory.follow(accounts, now: now)
        if memory != known { save() }
        await tell()
    }

    /// One run at a time, or two digests in a row would tell the same thing
    /// twice; what came in meanwhile is taken by another round.
    private func tell() async {
        hasMore = true
        guard !isTelling else { return }
        isTelling = true
        defer { isTelling = false }
        while hasMore {
            hasMore = false
            await tellNews()
            await takeBack()
        }
    }

    private func tellNews() async {
        guard let delivery, isOn, let accounts else { return }
        let news = ResetAlerts.news(for: accounts, told: memory)
        guard !news.isEmpty else { return }
        let answer = await delivery.permission()
        if answer != permission { permission = answer }
        for item in news {
            // Off, refused, or not taken by macOS: not marked as told, so the
            // next look tries again.
            guard isOn, answer == .allowed else { return }
            guard (try? await delivery.post(item.alert)) != nil else { continue }
            memory.announcements.append(item.told)
            save()
        }
    }

    /// Whatever was dismissed in the panel, or withdrawn by the vendor, leaves
    /// Notification Center too.
    private func takeBack() async {
        guard let delivery, isOn, let accounts,
              let allowed = ResetAlerts.standing(for: accounts), allowed != standing
        else { return }
        standing = allowed
        let stale = await delivery.delivered().subtracting(allowed)
        if !stale.isEmpty { delivery.withdraw(stale) }
    }

    private func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Not written: told again after a restart, which beats not at all.
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(memory).write(to: fileURL, options: .atomic)
    }
}
