import Foundation

/// `agent-usage resets off|on [--account <name>]` (spec §10). It writes the
/// setting itself, so "off" needs no engine; the running one reads it before
/// every request anyway. "On" is only for a person who has read the risk
/// (`CommandAudience`), "off" for anybody.
public struct SavedResetsCommand {
    public enum Verb: String, Sendable { case on, off }

    /// What went wrong, for stderr and the exit code.
    public struct Refusal: Error, Equatable {
        public let message: String
        public let code: Int32

        static func badQuery(_ message: String) -> Refusal { Refusal(message: message, code: 19) }
    }

    /// One folder whose agent has such a list.
    struct Account {
        let key: String
        let name: String
        let providerID: String
        /// Whoever is signed in there now, by the file the app reads anyway.
        let owner: String?
        /// Whoever was before, and is still asked about on their return.
        let earlier: [String]
        let words: SavedResetsWords
    }

    let defaults: UserDefaults
    let bundleID: String
    let roots: StorageScope.Roots
    let providers: [any UsageProvider]
    let now: Date

    public init(defaults: UserDefaults = AppDefaults.open(), bundleID: String = AppIdentity.bundleID) {
        self.init(
            defaults: defaults, bundleID: bundleID, roots: .standard,
            providers: HarnessResolution.standardProviders(), now: Date())
    }

    init(
        defaults: UserDefaults, bundleID: String, roots: StorageScope.Roots, providers: [any UsageProvider], now: Date
    ) {
        self.defaults = defaults
        self.bundleID = bundleID
        self.roots = roots
        self.providers = providers
        self.now = now
    }

    private var switches: SavedResetsSwitch { SavedResetsSwitch(defaults) }

    // MARK: - Whose

    private func accounts() -> [Account] {
        let stored = ProfileStore.load(from: defaults)
        return providers.filter { $0.savedResets != nil }.flatMap { provider in
            ProfileStore.resolved(stored, provider: provider, now: now).filter(\.isEnrolled).compactMap { profile in
                let provider = profile.isDefault ? provider : profile.home.map(provider.withHome) ?? provider
                guard let words = provider.savedResets?.words else { return nil }
                let identity = provider.accountIdentity?.currentIdentity()
                let owner = identity.map { SavedResetsLedger.owner(of: $0.key) }
                let known = AccountPresenceLedger(
                    directory: StorageScope.supportDirectory(
                        bundleID: bundleID, providerID: profile.providerID, profileID: profile.id, roots: roots))
                let earlier = Set(known.epochs.map { SavedResetsLedger.owner(of: $0.account.key) })
                return Account(
                    key: profile.key,
                    name: ProfileFacts.label(profile: profile, identity: identity, fallback: provider.agentName),
                    providerID: provider.id, owner: owner,
                    earlier: earlier.filter { $0 != owner }.sorted(), words: words)
            }
        }
    }

    /// `--account` as every other noun understands it.
    private func select(_ flag: String?, digest: LiveState?) throws(Refusal) -> [Account] {
        let all = accounts()
        guard let flag else { return all }
        let stored = ProfileStore.load(from: defaults)
        let profiles = providers.flatMap { ProfileStore.resolved(stored, provider: $0, now: now) }
        switch ProfileSelector.resolve(
            flag: flag, provider: nil, environment: [:], digest: digest, profiles: profiles,
            homes: providers.map { ProfileSelector.Homes(provider: $0) })
        {
        case .failure(let unknown):
            throw Refusal(message: unknown.message, code: unknown.kind == .noMatch ? 20 : 19)
        case .success(let selection):
            guard let account = all.first(where: { $0.key == selection.id }) else {
                throw Refusal(message: "'\(flag)' has no saved resets", code: 20)
            }
            return [account]
        }
    }

    /// The only arguments there are.
    static func parse(_ rest: [String]) throws(Refusal) -> String? {
        switch rest.count {
        case 0: return nil
        case 2 where rest[0] == "--account" && !rest[1].hasPrefix("-"): return rest[1]
        default: throw .badQuery("usage: \(CommandName.current) resets off|on [--account <name>]")
        }
    }

    private static func noSignIn(_ accounts: [Account]) -> Refusal {
        let names = accounts.map(\.name)
        return Refusal(
            message: names.isEmpty ? "no account here has saved resets" : "nobody is signed in to \(list(names))",
            code: 26)
    }

    static func list(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and \(last)"
    }

    // MARK: - Off

    /// What to print. Without an account it means every one.
    public func turnOff(_ rest: [String], digest: LiveState?) throws(Refusal) -> String {
        let chosen = try select(Self.parse(rest), digest: digest)
        let here = chosen.filter { $0.owner != nil }
        let earlier = chosen.flatMap(\.earlier).filter { switches.standing(of: $0).isOn }
        guard !here.isEmpty || !earlier.isEmpty else { throw Self.noSignIn(chosen) }

        let owners = Set(here.compactMap(\.owner) + earlier)
        guard owners.map({ switches.turnOff($0, now: now) }).allSatisfy(\.self) else { throw Self.notSaved }

        let isOne = here.count == 1, names = here.isEmpty ? chosen.map(\.name) : here.map(\.name)
        let wasAsked = chosen.contains { account in
            let directory = StorageScope.providerDirectory(
                bundleID: bundleID, providerID: account.providerID, roots: roots)
            return !owners.allSatisfy { SavedResetsLedger.wasNeverAsked($0, in: directory) }
        }
        return "Saved resets are off for \(Self.list(names)). "
            + "Nothing \(wasAsked ? "more is" : "was") asked for \(isOne ? "it" : "them")."
    }

    // MARK: - On

    /// What a person has to read and say yes to first.
    public struct Question: Sendable {
        public let text: String
        public let accountKey: String
        fileprivate let name: String
        fileprivate let owner: String
        /// It is on already, and nobody has to be asked.
        public let isOnAlready: Bool
    }

    public func question(_ rest: [String], digest: LiveState?, audience: CommandAudience) throws(Refusal) -> Question {
        let flag = try Self.parse(rest)
        guard audience.isPerson else {
            throw .badQuery("turning saved resets on needs a person at a terminal, to read what it risks")
        }
        let chosen = try select(flag, digest: digest)
        guard chosen.count <= 1 else {
            throw .badQuery("which account? --account <name>: \(chosen.map(\.name).joined(separator: ", "))")
        }
        guard let account = chosen.first, let owner = account.owner else { throw Self.noSignIn(chosen) }
        let standing = switches.standing(of: owner)
        let isOnAlready = standing.isOn && standing.from.map { $0 <= now } ?? true
        let paragraphs = isOnAlready
            ? ["Saved resets are on for \(account.name)."]
            : ["Saved resets for \(account.name)", account.words.consent, account.words.withoutIt]
        return Question(
            text: paragraphs
                .map { SavedResetsNotice.wrap($0, width: min(max(audience.columns, 20), 80)).joined(separator: "\n") }
                .joined(separator: "\n"),
            accountKey: account.key, name: account.name, owner: owner, isOnAlready: isOnAlready)
    }

    /// Yes. Somebody else may have signed in while the question was open.
    public func turnOn(_ question: Question) throws(Refusal) -> String {
        guard accounts().contains(where: { $0.key == question.accountKey && $0.owner == question.owner }) else {
            throw Refusal(message: "somebody else signed in meanwhile; nothing was changed", code: 26)
        }
        guard switches.turnOn(question.owner, now: now) else { throw Self.notSaved }
        return "Saved resets are on for \(question.name)."
    }

    /// What was typed; nil at the end of the input.
    public static func isYes(_ answer: String?) -> Bool {
        ["y", "yes"].contains(answer?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// An engine is there, and says nothing of it: a busy one, an older one, or
    /// one that doesn't meter the account.
    public static let notTakenUp = "The running engine hasn't taken it up yet."

    /// "Next check 20:44.", as soon as an engine says so for this account.
    public static func nextCheck(_ question: Question, digest: LiveState?, now: Date) -> String? {
        let section = digest?.profiles?.first { $0.id == question.accountKey }
        guard let status = section?.engine?.savedResets, status.owner == question.owner,
              let line = status.waitLine(at: now)
        else { return nil }
        return line.prefix(1).uppercased() + line.dropFirst() + (line.hasSuffix("…") ? "" : ".")
    }

    private static let notSaved = Refusal(message: "the setting couldn't be saved", code: 29)
}
