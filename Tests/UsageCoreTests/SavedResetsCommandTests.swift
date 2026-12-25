import Foundation
import Testing

@testable import UsageCore

/// `resets off` and `resets on`, and to whom a command may show the notice.
/// Settings and homes of their own; nothing is asked of any vendor.
@Suite("Saved resets: commands")
struct SavedResetsCommandTests {
    private final class Rig {
        let root = FileManager.default.temporaryDirectory.appending(path: "resets-command-\(UUID().uuidString)")
        let suite = "resets-command-\(UUID().uuidString)"
        let now = DigestQueryTests.iso("2027-01-10T08:00:00Z")
        var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
        var switches: SavedResetsSwitch { SavedResetsSwitch(defaults) }
        var userHome: URL { root.appending(path: "home") }
        var roots: StorageScope.Roots {
            StorageScope.Roots(support: root.appending(path: "support"), caches: root.appending(path: "caches"))
        }
        var command: SavedResetsCommand {
            SavedResetsCommand(
                defaults: defaults, bundleID: "com.test.command", roots: roots,
                providers: [
                    ClaudeProvider(
                        home: ClaudeHome.standard(userHome: userHome), credentials: CredentialChain(sources: []),
                        client: stubbedClient()),
                    CodexProvider(),
                ], now: now)
        }

        /// The standard folder and one more for each other name.
        init(emails: [String?], names: [String] = ["Client work", "personal"]) throws {
            var profiles: [Profile] = []
            for (index, email) in emails.enumerated() {
                let home = userHome.appending(path: index == 0 ? ".claude" : ".claude-\(names[index])")
                try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
                profiles.append(
                    Profile(
                        id: index == 0 ? Profile.defaultID : "f\(index)", providerID: "claude",
                        home: index == 0 ? nil : home, nickname: names[index], order: index, addedAt: now))
                if let email { try signIn(email, at: index, names: names) }
            }
            ProfileStore.save(profiles, to: defaults)
        }

        func signIn(_ email: String, at index: Int = 0, names: [String] = ["Client work", "personal"]) throws {
            let file = index == 0
                ? userHome.appending(path: ".claude.json")
                : userHome.appending(path: ".claude-\(names[index])/.claude.json")
            try PromotionTests.record(email: email) { $0 = [:] }.write(to: file)
        }

        func teardown() {
            UserDefaults().removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func owner(_ email: String) -> String { SavedResetsLedger.owner(of: "u-\(email)|o") }
    private let a = "a@example.com", b = "b@example.com"
    private let person = CommandAudience(
        areTerminals: true, isInForeground: true, environment: ["TERM": "xterm-256color"], columns: 80)

    private func code(_ work: () throws -> Any) -> Int32? {
        do {
            _ = try work()
            return nil
        } catch {
            return (error as? SavedResetsCommand.Refusal)?.code
        }
    }

    // MARK: - Off

    @Test("off without a name means every account, and says so; no engine, nobody has to be a person")
    func offForAll() throws {
        let rig = try Rig(emails: [a, b])
        defer { rig.teardown() }
        #expect(try rig.command.turnOff([], digest: nil)
            == "Saved resets are off for Client work and personal. Nothing was asked for them.")
        #expect([a, b].allSatisfy { rig.switches.standing(of: owner($0)) == .turnedOff })
        // Already so: the same answer.
        #expect(code { try rig.command.turnOff([], digest: nil) } == nil)
    }

    @Test("off for one: the other keeps its own; after a first request it doesn't claim there was none")
    func offForOne() throws {
        let rig = try Rig(emails: [a, b])
        defer { rig.teardown() }
        rig.switches.turnOn(owner(a), now: rig.now)
        rig.switches.turnOn(owner(b), now: rig.now)
        let directory = StorageScope.providerDirectory(bundleID: "com.test.command", providerID: "claude", roots: rig.roots)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let asked = #"{"version":1,"accounts":{"\#(owner(b))":{"askedAt":"2027-01-10T07:00:00Z"}}}"#
        try Data(asked.utf8).write(to: directory.appending(path: "resets-request.json"))
        #expect(try rig.command.turnOff(["--account", "personal"], digest: nil)
            == "Saved resets are off for personal. Nothing more is asked for it.")
        #expect(rig.switches.standing(of: owner(a)).isOn && !rig.switches.standing(of: owner(b)).isOn)
        // A record that can't be read may hold a request.
        try Data("{".utf8).write(to: directory.appending(path: "resets-request.json"))
        #expect(try rig.command.turnOff(["--account", "Client work"], digest: nil).contains("Nothing more"))
    }

    @Test("off reaches who was signed in here before and would be asked about on their return")
    func offForEarlier() throws {
        let rig = try Rig(emails: [b])
        defer { rig.teardown() }
        rig.switches.turnOn(owner(a), now: rig.now)
        var known = AccountPresenceLedger(
            directory: StorageScope.supportDirectory(
                bundleID: "com.test.command", providerID: "claude", profileID: "default", roots: rig.roots))
        known.observe(AccountIdentity(accountUuid: "u-\(a)", organizationUuid: "o"), at: rig.now - 86400)
        _ = try rig.command.turnOff([], digest: nil)
        #expect([a, b].allSatisfy { rig.switches.standing(of: owner($0)) == .turnedOff })
    }

    @Test("exit codes: wrong use 19, no such account 20, nobody signed in 26")
    func codes() throws {
        let rig = try Rig(emails: [a, nil])
        defer { rig.teardown() }
        #expect(code { try rig.command.turnOff(["now"], digest: nil) } == 19)
        #expect(code { try rig.command.turnOff(["--account"], digest: nil) } == 19)
        #expect(code { try rig.command.turnOff(["--account", "nobody"], digest: nil) } == 20)
        #expect(code { try rig.command.turnOff(["--account", "codex"], digest: nil) } == 20)
        #expect(code { try rig.command.turnOff(["--account", "personal"], digest: nil) } == 26)
        #expect(rig.switches.standing(of: owner(a)) == .notShown)
        // One of two is signed in: that one, and only that one is named.
        #expect(try rig.command.turnOff([], digest: nil).hasPrefix("Saved resets are off for Client work. "))
    }

    // MARK: - On

    @Test("on needs a person, one account and a sign-in, and shows the risk; only the yes changes anything")
    func on() throws {
        let rig = try Rig(emails: [a, b])
        defer { rig.teardown() }
        let one = ["--account", "personal"]
        var script = person
        script.areTerminals = false
        #expect(code { try rig.command.question(one, digest: nil, audience: script) } == 19)
        #expect(code { try rig.command.question([], digest: nil, audience: person) } == 19)

        let question = try rig.command.question(one, digest: nil, audience: person)
        let words = ClaudeProvider().savedResets!.words
        #expect(question.text.replacingOccurrences(of: "\n", with: " ").contains(words.consent))
        #expect(question.text.split(separator: "\n").allSatisfy { $0.count <= 80 } && !question.isOnAlready)
        #expect(rig.switches.standing(of: owner(b)) == .notShown)
        #expect(try rig.command.turnOn(question) == "Saved resets are on for personal.")
        // Their own yes, so there is no wait; the other account is as it was.
        #expect(rig.switches.mayAsk(owner(b), at: rig.now) && rig.switches.standing(of: owner(a)) == .notShown)
        #expect(try rig.command.question(one, digest: nil, audience: person).isOnAlready)
    }

    @Test("somebody else signed in while the question was open: nobody is turned on")
    func onForSomebodyElse() throws {
        let rig = try Rig(emails: [a])
        defer { rig.teardown() }
        let question = try rig.command.question([], digest: nil, audience: person)
        try rig.signIn(b)
        #expect(code { try rig.command.turnOn(question) } == 26)
        #expect([a, b].allSatisfy { rig.switches.standing(of: owner($0)) == .notShown })
    }

    @Test("in the ten minutes after the notice it isn't on yet, so the question is asked")
    func onDuringTheWait() throws {
        let rig = try Rig(emails: [a])
        defer { rig.teardown() }
        #expect(rig.switches.noteShown(owner(a), at: rig.now))
        #expect(try !rig.command.question([], digest: nil, audience: person).isOnAlready)
    }

    @Test("only a yes is one, with or without a space after it")
    func yes() {
        for answer in ["y", "Y", "yes", " YES ", "y\r"] { #expect(SavedResetsCommand.isYes(answer), "\(answer)") }
        for answer in ["", "n", "yess", "y n", "ok", nil] as [String?] { #expect(!SavedResetsCommand.isYes(answer)) }
    }

    // MARK: - Who reads it

    @Test("a person: three terminals, in front, with no agent or CI about")
    func audience() {
        #expect(person.isPerson)
        var other = person
        other.areTerminals = false
        #expect(!other.isPerson)
        other = person
        other.isInForeground = false
        #expect(!other.isPerson)
        for term in ["dumb", "", nil] as [String?] {
            other = person
            other.environment["TERM"] = term
            #expect(!other.isPerson)
        }
        for name in AgentShell.variables() {
            other = person
            other.environment[name] = ""
            #expect(!other.isPerson, "\(name)")
        }
    }

    @Test("every agent the app meters says which variables it sets, and the digest hands them on")
    func variables() {
        let providers = HarnessResolution.standardProviders()
        #expect(providers.allSatisfy { !$0.agentShellVariables.isEmpty })
        #expect(AgentShell.variables().contains("AI_AGENT") && AgentShell.variables().contains("CI"))
        var ledger = NoticeLedger()
        let now = DigestQueryTests.iso("2027-01-10T08:00:00Z")
        NoticeDetector.apply(savedResetsOf: "a", standing: .notShown, now: now, into: &ledger)
        let card = { NoticePhrasing.card(pending: ledger.pending, serviceName: "S", now: now).items.first }
        #expect(card()?.agentVariables == AgentShell.variables())
        _ = ledger.update(id: Notice.savedResetsOnID(owner: "a")) { $0.seenAt = now }
        #expect(card() != nil && card()?.agentVariables == nil)
    }

    @Test("not after output that is for a program")
    func quiet() {
        for arguments in [
            ["limits"], ["limits", "--account", "personal"], ["resets"], ["notices"], ["cost", "today"],
        ] {
            #expect(person.mayRead(noticeAfter: arguments), "\(arguments)")
        }
        for arguments in [
            ["limits", "--json"], ["limits", "--raw"], ["notices", "--check"], ["prompt"], ["headroom", "--cap", "90"],
            ["limits", "--digest", "demo.json"], [],
        ] {
            #expect(!person.mayRead(noticeAfter: arguments), "\(arguments)")
        }
    }

    @Test("the text whole, no line longer than the window, and the way out below")
    func text() {
        let words = ClaudeProvider().savedResets!.words
        let notice = SavedResetsNotice(
            title: words.onTitle, text: words.onText,
            accounts: [.init(id: "1", owner: "a", name: "Client work", profile: nil)], unshown: ["1"])
        for columns in [40, 80, 200] {
            let text = notice.terminalText(columns: columns, command: "agent-usage")
            let flat = text.replacingOccurrences(of: "\n", with: " ")
            #expect(flat.contains(words.onText) && flat.contains("For Client work."))
            #expect(text.hasSuffix("Turn it off:  agent-usage resets off\n"))
            #expect(text.split(separator: "\n").allSatisfy { $0.count <= min(columns, 80) + 8 })
        }
    }
}
