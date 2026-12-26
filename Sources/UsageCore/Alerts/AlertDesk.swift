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
    /// Hands one over for later, in place of any with the same id.
    func schedule(_ planned: PlannedAlert) async throws
    /// What macOS still holds of those, as it was handed over.
    func waiting() async -> [PlannedAlert]
    func cancel(_ ids: Set<String>)
}

/// Switch, memory and delivery around the rules (`ResetAlerts` for what is
/// announced, `SavedResetAlerts` for an account's own list,
/// `UnshownNoticeAlerts` for the notice that those are on). It lives in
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
    @ObservationIgnored private let calendar: () -> Calendar
    @ObservationIgnored private let locale: Locale
    /// Since when the app has been open on a Mac that was awake. What was due
    /// before that came unseen, or not at all.
    @ObservationIgnored private var watchingSince: Date
    /// Seconds the Mac has been awake, at that moment.
    @ObservationIgnored private let uptime: @MainActor (Date) -> TimeInterval
    @ObservationIgnored private var lastCall: (at: Date, uptime: TimeInterval)
    @ObservationIgnored private var memory = AlertMemory()
    /// What the file holds. Differs from `memory` until a write succeeds.
    @ObservationIgnored private var saved = AlertMemory()
    /// Nil before the first look: nobody is known yet, which is not "nobody".
    @ObservationIgnored private var accounts: [AlertAccount]?
    @ObservationIgnored private var lookedAt = Date.distantPast
    /// The alerts that were last allowed to stay, so that Notification Center
    /// is asked only when that changed.
    @ObservationIgnored private var standing: Standing?
    /// macOS may hold reminders of ours. With alerts on, true at first: whoever
    /// ran before may have left some. With alerts never on, macOS isn't touched.
    @ObservationIgnored private var mayHaveWaiting: Bool
    /// The clock of the newest call: a round that began before it goes on with it.
    @ObservationIgnored private var clock = Date.distantPast
    /// When the running round of `tell` began.
    @ObservationIgnored private var tellingSince: Date?
    @ObservationIgnored private var hasMore = false

    private struct Standing: Equatable {
        /// Nil while that can't be told for every account.
        let announced: Set<String>?
        let saved: SavedResetAlerts.Standing
        /// Nil as above.
        let unshown: Set<String>?

        func allows(_ id: String) -> Bool {
            if SavedResetAlerts.isOurs(id) { return saved.allows(id) }
            if let owners = UnshownNoticeAlerts.owners(in: id) {
                return unshown.map { !$0.isDisjoint(with: owners) } ?? true
            }
            return announced.map { $0.contains(id) } ?? true
        }
    }

    public init(
        defaults: UserDefaults, fileURL: URL, delivery: any AlertDelivery, startedAt: Date = Date(),
        calendar: @escaping () -> Calendar = { .current }, locale: Locale = .current,
        uptime: @escaping @MainActor (Date) -> TimeInterval = { _ in ProcessInfo.processInfo.systemUptime }
    ) {
        self.defaults = defaults
        self.fileURL = fileURL
        self.delivery = delivery
        watchingSince = startedAt
        self.calendar = calendar
        self.locale = locale
        self.uptime = uptime
        lastCall = (startedAt, uptime(startedAt))
        isOn = defaults.bool(forKey: Self.onKey)
        mayHaveWaiting = defaults.bool(forKey: Self.onKey)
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
        watchingSince = .distantPast
        calendar = { .current }
        locale = .current
        uptime = { _ in 0 }
        lastCall = (.distantPast, 0)
        mayHaveWaiting = false
        self.isOn = isOn
        self.permission = permission
    }

    /// Turning it on is the ONE place macOS's prompt can come from (§10).
    public func setOn(_ on: Bool, now: Date = Date()) async {
        guard let delivery else { return }
        isOn = on
        defaults?.set(on, forKey: Self.onKey)
        // Off too: whatever is there goes, also what the file lost track of.
        mayHaveWaiting = true
        if on { permission = await delivery.ask() }
        await tell(now: now)
    }

    /// The answer can change in System Settings while the app runs.
    public func readPermission(now: Date = Date()) async {
        guard let delivery else { return }
        permission = await delivery.permission()
        await tell(now: now)
    }

    /// Every shown account, at every new digest. Call it only with a digest in
    /// hand: the alerts of an account that is missing here are taken back.
    public func look(at accounts: [AlertAccount], now: Date = Date()) async {
        memory.settleQuiet(self.accounts ?? [], accounts, now: now)
        self.accounts = accounts
        lookedAt = now
        // Off or refused too: an offer that ends meanwhile has still ended.
        memory.follow(accounts, now: now)
        memory.followSaved(accounts, now: now)
        await tell(now: now)
    }

    /// The person deletes the account's data: what was told of it goes too.
    public func forget(account: String, now: Date = Date()) async {
        accounts?.removeAll { $0.key == account }
        memory.announcements.removeAll { $0.account == account }
        memory.lists.removeAll { $0.account == account }
        await tell(now: now)
    }

    /// Whose saved resets it still knows of for an account
    /// (`SavedResetsStatus.owner`), also after somebody else signed in there.
    public func savedOwners(of account: String) -> [String] {
        memory.lists.filter { $0.account == account }.map(\.owner)
    }

    /// Longer than macOS ever takes to answer.
    static let givesUpAfter: TimeInterval = 600

    /// One run at a time, or two digests in a row would tell the same thing
    /// twice; what came in meanwhile is taken by another round. A run that
    /// macOS never answers is given up, or no alert would come until the app
    /// is started again.
    private func tell(now: Date) async {
        hasMore = true
        clock = now
        noteSleep(now: now)
        if let tellingSince, abs(now.timeIntervalSince(tellingSince)) < Self.givesUpAfter { return }
        tellingSince = now
        defer { if tellingSince == now { tellingSince = nil } }
        while hasMore {
            hasMore = false
            await save()
            await tellNews()
            await tellSaved()
            await tellUnshown()
            await takeBack()
        }
    }

    /// More time has passed than the Mac was awake for: it slept, or its clock
    /// was set.
    private func noteSleep(now: Date) {
        let uptime = uptime(now)
        if now.timeIntervalSince(lastCall.at) - (uptime - lastCall.uptime) > Self.macOSIsLate {
            watchingSince = now
        }
        lastCall = (now, uptime)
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

    /// Somebody still has to be shown the notice that saved resets are on.
    private func tellUnshown() async {
        guard let delivery, isOn, let accounts else { return }
        let news = UnshownNoticeAlerts.news(
            for: accounts, told: memory.toldUnshown ?? [], now: clock, calendar: calendar(), locale: locale)
        guard !news.isEmpty else { return }
        let answer = await delivery.permission()
        if answer != permission { permission = answer }
        for item in news {
            guard isOn, answer == .allowed else { return }
            guard (try? await delivery.post(item.alert)) != nil else { continue }
            memory.toldUnshown = (memory.toldUnshown ?? []) + item.owners
            standing = nil
            await save()
        }
    }

    /// An account's own list: what is new, and the reminders. Those are handed
    /// to macOS ahead of time, so they come with the app closed.
    private func tellSaved() async {
        guard let delivery, memory.hasSavedResets || mayHaveWaiting else { return }
        guard isOn else { return await takeBackWaiting(delivery) }
        if memory.hasSavedResets {
            let answer = await delivery.permission()
            if answer != permission { permission = answer }
            // Refused, macOS would drop them without a word when they fall due.
            guard isOn, answer == .allowed else { return await takeBackWaiting(delivery) }
        }
        guard let accounts else { return }
        let news = SavedResetAlerts.news(
            for: accounts, told: memory, now: clock, calendar: calendar(), locale: locale)
        for item in news {
            guard isOn else { return }
            guard (try? await delivery.post(item.alert)) != nil else { continue }
            let toldAt = clock
            memory.edit(item.name.reset, account: item.name.account) {
                $0.told = item.count
                $0.toldAt = toldAt
                $0.isQuiet = false
            }
            standing = nil
            await save()
        }
        await remind(delivery, accounts)
        await save()
    }

    /// Macs sleep, restart and are switched off: what fell due is compared with
    /// what macOS still holds and what it shows.
    private func remind(_ delivery: any AlertDelivery, _ accounts: [AlertAccount]) async {
        let waiting = Dictionary(
            await delivery.waiting().filter { SavedResetAlerts.isOurs($0.alert.id) }.map { ($0.alert.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let now = clock
        let plan = SavedResetAlerts.plan(
            for: accounts, told: memory, now: now, calendar: calendar(), locale: locale)
        let delivered = plan.due.isEmpty ? [] : await delivery.delivered()
        for due in plan.due {
            guard isOn else { return }
            let id = due.planned.alert.id
            // About to come by itself.
            if waiting[id] != nil, now.timeIntervalSince(due.planned.at) < Self.macOSIsLate { continue }
            let wasGiven = memory.reset(due.name.reset, account: due.name.account)?.given.contains(due.step) ?? false
            // Neither waiting nor there: it came and was cleared away, unless
            // nobody was watching. Then a restart or the Mac's sleep may have
            // swallowed it.
            let hasCome = delivered.contains(id)
                || (waiting[id] == nil && wasGiven && due.planned.at >= watchingSince)
            // In place of the one that waits: it has the same id. Cancelling
            // that id now could take the new one along.
            if !hasCome, (try? await delivery.post(due.planned.alert)) == nil { continue }
            memory.edit(due.name.reset, account: due.name.account) { $0.shown = due.step }
            standing = nil
        }
        var hasScheduled = false
        for later in plan.later {
            if waiting[later.planned.alert.id] != later.planned {
                guard isOn else { return await takeBackWaiting(delivery) }
                // Too close to be replaced: the old one is about to come.
                if waiting[later.planned.alert.id] != nil,
                   later.planned.at.timeIntervalSince(now) < Self.macOSIsLate { continue }
                guard (try? await delivery.schedule(later.planned)) != nil else { continue }
                mayHaveWaiting = true
                hasScheduled = true
            }
            memory.edit(later.name.reset, account: later.name.account) {
                if !$0.given.contains(later.step) { $0.given.append(later.step) }
            }
        }
        let wanted = Set((plan.later + plan.due).map(\.planned.alert.id))
        let stale = waiting.keys.filter { !wanted.contains($0) && !plan.standing.allows($0) }
        cancel(Set(stale), delivery)
        // Not while a list is still to come, nor when they were forgotten as
        // they were being handed over: another round looks again.
        if !memory.hasSavedResets, !hasScheduled, plan.standing.untouched.isEmpty { mayHaveWaiting = false }
    }

    /// How long macOS gets to deliver what is due.
    static let macOSIsLate: TimeInterval = 60

    /// Alerts are off or refused: macOS holds nothing of ours. What was told
    /// stays told. Off, and nothing was ever handed over, macOS isn't touched.
    private func takeBackWaiting(_ delivery: any AlertDelivery) async {
        guard mayHaveWaiting || memory.lists.contains(where: { $0.resets.contains { !$0.given.isEmpty } })
        else { return }
        cancel(Set(await delivery.waiting().map(\.alert.id).filter(SavedResetAlerts.isOurs)), delivery)
        for list in memory.lists.indices {
            for reset in memory.lists[list].resets.indices { memory.lists[list].resets[reset].given = [] }
        }
        mayHaveWaiting = false
        await save()
    }

    /// One that isn't held any more was never handed over: if it falls due
    /// after all, it is sent.
    private func cancel(_ ids: Set<String>, _ delivery: any AlertDelivery) {
        guard !ids.isEmpty else { return }
        delivery.cancel(ids)
        for id in ids { note(id) { reset, step in reset.given.removeAll { $0 == step } } }
    }

    private func note(_ id: String, _ body: (inout AlertMemory.Reset, Int) -> Void) {
        for list in memory.lists {
            for reset in list.resets {
                let name = SavedResetAlerts.Name(account: list.account, reset: reset.id)
                guard let step = ResetReminders.steps.first(where: { name.id($0) == id }) else { continue }
                memory.edit(reset.id, account: list.account) { body(&$0, step) }
            }
        }
    }

    /// Whatever was dismissed in the panel, withdrawn by the vendor, used or
    /// over leaves Notification Center too.
    private func takeBack() async {
        guard let delivery, isOn, let accounts else { return }
        let allowed = Standing(
            announced: ResetAlerts.standing(for: accounts),
            saved: SavedResetAlerts.plan(
                for: accounts, told: memory, now: clock, calendar: calendar(), locale: locale).standing,
            unshown: UnshownNoticeAlerts.standing(for: accounts))
        guard allowed != standing else { return }
        standing = allowed
        let stale = await delivery.delivered().filter { !allowed.allows($0) }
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
