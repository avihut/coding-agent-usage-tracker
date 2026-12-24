import Foundation

/// One signed-in identity, as the agent's own config records it. This is
/// what an account-presence epoch is an observation OF — never fetched,
/// never transmitted, read from a local file the agent already maintains.
public struct AccountIdentity: Codable, Sendable, Equatable {
    public let accountUuid: String
    /// Epoch identity is the (account, organization) PAIR: quotas and
    /// billing attach to the organization, and one account in two orgs is
    /// two different budgets. Empty when the agent records none.
    public let organizationUuid: String
    public let email: String?
    public let displayName: String?
    public let organizationName: String?
    /// The org's rate-limit tier ("default_claude_max_20x") — display only.
    public let tier: String?

    public init(
        accountUuid: String, organizationUuid: String, email: String? = nil,
        displayName: String? = nil, organizationName: String? = nil,
        tier: String? = nil
    ) {
        self.accountUuid = accountUuid
        self.organizationUuid = organizationUuid
        self.email = email
        self.displayName = displayName
        self.organizationName = organizationName
        self.tier = tier
    }

    /// The comparison key deciding "same signed-in identity". Tier, name,
    /// and even email may be edited server-side without a re-login — only
    /// the uuid pair defines an epoch boundary.
    public var key: String { "\(accountUuid)|\(organizationUuid)" }

    /// What surfaces call this account. Email is the label of record; the
    /// uuid prefix is the last resort for a record that carries none.
    public var label: String { email ?? String(accountUuid.prefix(8)) }
}

/// Where a provider's agent records which account is signed in — the
/// account-presence seam, opt-in exactly like `statusFeed`: nil means the
/// provider tracks no accounts and every presence surface simply doesn't
/// exist for it.
///
/// Sources are read-only by contract, and local-only by §10: an identity
/// read must never spend a network request, and must never touch credential
/// stores (the Keychain path stays exactly as the credentials chain left
/// it — no new reads, so no new consent prompts, ever).
public protocol AccountIdentitySource: Sendable {
    /// One read of "who is signed in right now". Nil is a real observation
    /// — signed out, or the record is missing/unreadable — never an error.
    func currentIdentity() -> AccountIdentity?
    /// The same read, with whatever else the record says about the account.
    /// One pass over the file: the engine asks this, on its landing points.
    func currentRecord() -> AccountRecord
    /// What the privacy card names ("~/.claude.json (read-only)").
    var displayPath: String { get }
    /// The record also names the vendor's running promotions — the privacy
    /// card then says so.
    var readsPromotions: Bool { get }
}

extension AccountIdentitySource {
    public func currentRecord() -> AccountRecord { AccountRecord(identity: currentIdentity()) }
    public var readsPromotions: Bool { false }
}

/// One look at the agent's own account record.
public struct AccountRecord: Sendable, Equatable {
    public let identity: AccountIdentity?
    /// Nil when the record holds no such thing, or couldn't be read.
    public let promotions: PromotionReading?

    public init(identity: AccountIdentity?, promotions: PromotionReading? = nil) {
        self.identity = identity
        self.promotions = promotions
    }
}

/// Claude Code's identity record: the `oauthAccount` block of
/// `~/.claude.json`, which `/login` rewrites — and, from the same read, the
/// promotions among its cached feature flags (`ClaudePromotions`, spec §10
/// amendment 2026-12-24). Nothing else in the file is decoded; the rest is
/// dropped with the read.
///
/// Deliberately NOT the Keychain: the credentials item carries tokens but
/// no identity, is rewritten on every routine token refresh (change ≠
/// switch), and reading it any new way risks re-opening the consent-prompt
/// story v0.82.1 closed. This is a plain file read, same class as the
/// transcript scans.
public struct ClaudeAccountIdentitySource: AccountIdentitySource {
    let fileURL: URL
    /// "~/.claude.json" for the standard home, "~/<home>/.claude.json" for
    /// a custom one — the privacy card's row.
    public let displayPath: String

    public init(fileURL: URL = ClaudeHome.standard.identityFileURL, displayPath: String? = nil) {
        self.fileURL = fileURL
        self.displayPath = displayPath ?? PathDisplay.abbreviated(fileURL)
    }

    private struct Shell: Decodable {
        let oauthAccount: OAuthAccount?
    }

    /// Both answers of one read, each decoded on its own: flags of a new
    /// shape can't cost the sign-in, nor the other way round.
    private struct Record: Decodable {
        let oauthAccount: OAuthAccount?
        let promotions: PromotionReading?

        private enum CodingKeys: String, CodingKey {
            case oauthAccount, cachedFeatureFlags, cachedFeatureFlagsAt
        }

        init(from decoder: any Decoder) throws {
            let file = try decoder.container(keyedBy: CodingKeys.self)
            oauthAccount = try? file.decode(OAuthAccount.self, forKey: .oauthAccount)
            let writtenAt = (try? file.decode(Double.self, forKey: .cachedFeatureFlagsAt))
                .map { Date(timeIntervalSince1970: $0 / 1000) }
            promotions = (try? file.decode(ClaudePromotions.self, forKey: .cachedFeatureFlags))
                .map { PromotionReading(promotions: $0.promotions, writtenAt: writtenAt) }
        }
    }

    private struct OAuthAccount: Decodable {
        let accountUuid: String?
        let organizationUuid: String?
        let emailAddress: String?
        let fullName: String?
        let displayName: String?
        let organizationName: String?
        let organizationRateLimitTier: String?
        /// The plan's current name ("Ultra"), from the profile the agent
        /// fetched — display only, never part of the identity.
        let planDisplayName: String?
    }

    /// The plan's name as the agent records it, from the same `oauthAccount`
    /// key — nil when this agent version records none. Display only: the plan
    /// label prefers it over a name built from the raw type and tier.
    public func planDisplayName() -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let shell = try? JSONDecoder().decode(Shell.self, from: data),
              let name = shell.oauthAccount?.planDisplayName?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty
        else { return nil }
        return name
    }

    public func currentIdentity() -> AccountIdentity? {
        guard let data = try? Data(contentsOf: fileURL),
              let shell = try? JSONDecoder().decode(Shell.self, from: data)
        else { return nil }
        return Self.identity(shell.oauthAccount)
    }

    public var readsPromotions: Bool { true }

    public func currentRecord() -> AccountRecord {
        guard let data = try? Data(contentsOf: fileURL),
              let record = try? JSONDecoder().decode(Record.self, from: data)
        else { return AccountRecord(identity: nil) }
        return AccountRecord(
            identity: Self.identity(record.oauthAccount), promotions: record.promotions)
    }

    private static func identity(_ account: OAuthAccount?) -> AccountIdentity? {
        guard let account, let uuid = account.accountUuid, !uuid.isEmpty else { return nil }
        return AccountIdentity(
            accountUuid: uuid,
            organizationUuid: account.organizationUuid ?? "",
            email: account.emailAddress,
            displayName: account.fullName ?? account.displayName,
            organizationName: account.organizationName,
            tier: account.organizationRateLimitTier)
    }
}
