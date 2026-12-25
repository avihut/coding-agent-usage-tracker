import Foundation

/// One agent home under one provider — the unit the app meters, one engine
/// each (multi-account metering, v0.96.0). "Profile" in code, "Account" in
/// the UI: what the person sees is which sign-in a home carries.
///
/// Every install has the implicit `default` profile (the provider's
/// standard home, `~/.claude`); its files and defaults keys keep the
/// pre-profile spelling. Further profiles are enrolled homes — a directory
/// Claude Code was pointed at through `CLAUDE_CONFIG_DIR` — identified by
/// `ProfileID.derive`, which doubles as Claude Code's Keychain suffix.
public struct Profile: Codable, Sendable, Equatable {
    public static let defaultID = StorageScope.defaultProfileID

    public let id: String
    public let providerID: String
    /// The home directory; nil for providers that have no such notion
    /// (Codex, Gemini — one fixed set of paths).
    public let home: URL?
    /// The person's name for it ("Work"); nil = label from the sign-in.
    public var nickname: String?
    /// One character for the menu bar cell; nil = first letter of the label.
    public var monogram: String?
    /// Metered at all. Off = no engine, no strip row, no cell — the profile
    /// stays listed in Settings for re-enabling.
    public var enabled: Bool
    /// Whether the menu bar shows a cell for it (the strip still lists it).
    public var showInMenuBar: Bool
    /// How its cell draws (0.97.0) — the app's renderer reads this; the
    /// daemon carries it and ignores it.
    public var menuBarForm: MenuBarForm
    /// Its own `NSStatusItem` rather than a cell in the shared one.
    public var ownMenuBarItem: Bool
    /// What its cell holds and in what order (0.98.0): the meters, and
    /// whatever was dragged in beside them. `MenuBarLayout.standard` for a
    /// record that never arranged anything — the daemon carries it and
    /// ignores it, like the form.
    public var menuBarElements: [MenuBarElement]
    /// The person's order in the strip and the bar; ties by `addedAt`.
    public var order: Int
    public let addedAt: Date
    /// Set on a DISCOVERED home the person dismissed rather than enrolled:
    /// the identity key the home carried at the time. The offer stays
    /// silent until `.claude.json` names another sign-in. Such a record is
    /// not a profile the engine meters (`isDismissed`).
    public var ignoredIdentityKey: String?
    /// The sign-in (`AccountIdentity.key`) whose saved limit resets a person
    /// turned on while that was still off from the start. No longer written:
    /// `SavedResetsSwitch` counts it as on until the switch is next used.
    public var savedResetsIdentityKey: String?

    enum CodingKeys: String, CodingKey {
        case id, providerID, homePath, nickname, monogram, enabled, showInMenuBar, menuBarForm,
            ownMenuBarItem, menuBarElements, order, addedAt, ignoredIdentityKey,
            savedResetsIdentityKey
    }

    public init(
        id: String, providerID: String, home: URL?, nickname: String? = nil,
        monogram: String? = nil, enabled: Bool = true, showInMenuBar: Bool = true,
        menuBarForm: MenuBarForm = .standard, ownMenuBarItem: Bool = false,
        menuBarElements: [MenuBarElement] = MenuBarLayout.standard,
        order: Int = 0, addedAt: Date, ignoredIdentityKey: String? = nil,
        savedResetsIdentityKey: String? = nil
    ) {
        self.id = id
        self.providerID = providerID
        self.home = home
        self.nickname = nickname
        self.monogram = monogram
        self.enabled = enabled
        self.showInMenuBar = showInMenuBar
        self.menuBarForm = menuBarForm
        self.ownMenuBarItem = ownMenuBarItem
        self.menuBarElements = MenuBarLayout.normalized(menuBarElements)
        self.order = order
        self.addedAt = addedAt
        self.ignoredIdentityKey = ignoredIdentityKey
        self.savedResetsIdentityKey = savedResetsIdentityKey
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        providerID = try container.decode(String.self, forKey: .providerID)
        home = try container.decodeIfPresent(String.self, forKey: .homePath).map { URL(filePath: $0) }
        nickname = try container.decodeIfPresent(String.self, forKey: .nickname)
        monogram = try container.decodeIfPresent(String.self, forKey: .monogram)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        showInMenuBar = try container.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? true
        // An unknown form (a newer writer's) reads as the standard one
        // rather than failing the whole list.
        menuBarForm = try container.decodeIfPresent(String.self, forKey: .menuBarForm)
            .flatMap(MenuBarForm.init(rawValue:)) ?? .standard
        ownMenuBarItem = try container.decodeIfPresent(Bool.self, forKey: .ownMenuBarItem) ?? false
        // Tokens, so an element a newer writer added drops out alone
        // rather than failing the record.
        menuBarElements = try container.decodeIfPresent([String].self, forKey: .menuBarElements)
            .map(MenuBarLayout.decode(tokens:)) ?? MenuBarLayout.standard
        order = try container.decodeIfPresent(Int.self, forKey: .order) ?? 0
        addedAt = try container.decode(Date.self, forKey: .addedAt)
        ignoredIdentityKey = try container.decodeIfPresent(String.self, forKey: .ignoredIdentityKey)
        savedResetsIdentityKey = try container.decodeIfPresent(
            String.self, forKey: .savedResetsIdentityKey)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(providerID, forKey: .providerID)
        try container.encodeIfPresent(home?.path, forKey: .homePath)
        try container.encodeIfPresent(nickname, forKey: .nickname)
        try container.encodeIfPresent(monogram, forKey: .monogram)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(showInMenuBar, forKey: .showInMenuBar)
        try container.encode(menuBarForm.rawValue, forKey: .menuBarForm)
        try container.encode(ownMenuBarItem, forKey: .ownMenuBarItem)
        try container.encode(MenuBarLayout.encode(menuBarElements), forKey: .menuBarElements)
        try container.encode(order, forKey: .order)
        try container.encode(addedAt, forKey: .addedAt)
        try container.encodeIfPresent(ignoredIdentityKey, forKey: .ignoredIdentityKey)
        try container.encodeIfPresent(savedResetsIdentityKey, forKey: .savedResetsIdentityKey)
    }

    public var isDefault: Bool { id == Self.defaultID }
    /// A dismissed discovery is remembered, not metered.
    public var isDismissed: Bool { ignoredIdentityKey != nil }
    /// Enrolled = a profile the host may run an engine for.
    public var isEnrolled: Bool { !isDismissed }

    /// "claude" for the default profile, "claude.<id>" otherwise — the
    /// prefix its per-meter popover prefs and ceiling key hang off.
    public var scopeKey: String {
        StorageScope.scopePrefix(providerID: providerID, profileID: id)
    }

    /// "~/.claude-personal"; nil for a home-less provider.
    public func displayHome(
        relativeTo userHome: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        home.map { PathDisplay.abbreviated($0, home: userHome) }
    }

    /// The implicit default profile for a provider, as it stands before the
    /// person edits anything.
    public static func standard(for provider: any UsageProvider, addedAt: Date) -> Profile {
        Profile(id: defaultID, providerID: provider.id, home: provider.homeDirectory, addedAt: addedAt)
    }
}

/// What the faces call a profile, decided once so the strip, the bar's
/// monogram, the CLI's `accounts` table and the Settings card agree.
public enum ProfileFacts {
    /// The nickname when set, else the signed-in email, else the home's
    /// directory name without its leading dot, else `fallback` — the
    /// harness's agent name, which is all a home-less provider has to go on
    /// (its one account would otherwise read "default"). Nil falls back to
    /// the id, as it did before harnesses were metered side by side.
    public static func label(
        profile: Profile, identity: AccountIdentity?, fallback: String? = nil
    ) -> String {
        if let nickname = profile.nickname?.trimmingCharacters(in: .whitespacesAndNewlines),
           !nickname.isEmpty {
            return nickname
        }
        if let email = identity?.email, !email.isEmpty { return email }
        if let name = profile.home?.lastPathComponent, !name.isEmpty {
            return name.hasPrefix(".") ? String(name.dropFirst()) : name
        }
        return fallback ?? profile.id
    }

    /// What to call an account where others may be looking — a banner, a lock
    /// screen: the nickname, else the word in the folder's name ("personal"
    /// from `~/.claude-personal`), else nothing. NEVER the email, which
    /// `label` falls back to; a nickname that looks like one counts as none.
    public static func privateName(_ profile: Profile) -> String? {
        let nickname = profile.nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
        return [nickname, homeSuffix(profile)].compactMap { $0 }
            .first { !$0.isEmpty && !$0.contains("@") }
    }

    /// The person's monogram when set; else, for a custom home, the first
    /// letter of the name they gave the directory (`.claude-personal` →
    /// "P" — two accounts' emails routinely share an initial, the folder
    /// names never do); else the label's first grapheme. Uppercased.
    public static func monogram(profile: Profile, label: String) -> String {
        if let monogram = profile.monogram?.trimmingCharacters(in: .whitespacesAndNewlines),
           let first = monogram.first {
            return String(first).uppercased()
        }
        if !profile.isDefault, let suffix = homeSuffix(profile), let first = suffix.first {
            return String(first).uppercased()
        }
        return label.first.map { String($0).uppercased() } ?? "?"
    }

    /// "personal" from `~/.claude-personal`, "work" from `~/.claude_work`;
    /// nil when the directory name carries no such suffix.
    static func homeSuffix(_ profile: Profile) -> String? {
        guard var name = profile.home?.lastPathComponent else { return nil }
        while let first = name.first, first == "." { name.removeFirst() }
        for separator in ["-", "_", "."] {
            if let range = name.range(of: separator) {
                let suffix = String(name[range.upperBound...])
                return suffix.isEmpty ? nil : suffix
            }
        }
        return nil
    }
}
