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
    /// What the file holds. Differs from `memory` until a write succeeds.
    @ObservationIgnored private var saved = AlertMemory()
    /// Nil before the first look: nobody is known yet, which is not "nobody".
    @ObservationIgnored private var accounts: [AlertAccount]?
    @ObservationIgnored private var lookedAt = Date.distantPast
    /// The alerts that were last allowed to stay, so that Notification Center
    /// is asked only when that changed.
    @ObservationIgnored private var standing: Set<String>?
    /// When the running round of `tell` began.
    @ObservationIgnored private var tellingSince: Date?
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
            saved = known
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
        lookedAt = now
        // Off or refused too: an offer that ends meanwhile has still ended.
        memory.follow(accounts, now: now)
        await tell(now: now)
    }

    /// Longer than macOS ever takes to answer.
    static let givesUpAfter: TimeInterval = 600

    /// One run at a time, or two digests in a row would tell the same thing
    /// twice; what came in meanwhile is taken by another round. A run that
    /// macOS never answers is given up, or no alert would come until the app
    /// is started again.
    private func tell(now: Date = Date()) async {
        hasMore = true
        if let tellingSince, abs(now.timeIntervalSince(tellingSince)) < Self.givesUpAfter { return }
        tellingSince = now
        defer { if tellingSince == now { tellingSince = nil } }
        while hasMore {
            hasMore = false
            await save()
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
            // One announcement can stand in two notices.
            guard memory.wants(item.key, account: item.account) else { continue }
            let foundAt = lookedAt
            guard (try? await delivery.post(item.alert)) != nil else { continue }
            memory.tell(item.key, account: item.account, at: foundAt)
            // It may be gone from the panel by now.
            standing = nil
            await save()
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
        guard !stale.isEmpty else { return }
        delivery.withdraw(stale)
        memory.takeBack(stale)
        await save()
    }

    /// Off the main thread, and only from `tell`, so one at a time. Not
    /// written: tried again at the next look, and after a restart told again,
    /// which beats not at all.
    private func save() async {
        guard let fileURL, memory != saved else { return }
        let memory = memory
        let isWritten = await Task.detached(priority: .utility) {
            (try? memory.write(to: fileURL)) != nil
        }.value
        if isWritten { saved = memory }
    }
}
