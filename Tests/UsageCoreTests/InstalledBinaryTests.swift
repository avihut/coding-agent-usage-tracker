import Foundation
import MachO
import Testing
@testable import UsageCore

/// The command line package against a Homebrew-shaped tree: what launchd is
/// told to run has to outlive the version that registered it.
@Suite struct InstalledBinaryTests {
    /// `<prefix>/Cellar/agent-usage/<version>/libexec/{usaged,agent-usage}`,
    /// `<prefix>/opt/agent-usage` → the installed version.
    private struct Prefix {
        let root: URL

        init() throws {
            root = InstalledBinary.real(FileManager.default.temporaryDirectory)
                .appending(path: "prefix-\(UUID().uuidString)")
            try FileManager.default.createDirectory(
                at: root.appending(path: "opt"), withIntermediateDirectories: true)
        }

        func keg(_ version: String) -> URL { root.appending(path: "Cellar/agent-usage/\(version)") }
        var opt: URL { root.appending(path: "opt/agent-usage") }

        func install(_ version: String) throws {
            let libexec = keg(version).appending(path: "libexec")
            try FileManager.default.createDirectory(at: libexec, withIntermediateDirectories: true)
            for name in ["usaged", "agent-usage"] {
                FileManager.default.createFile(
                    atPath: libexec.appending(path: name).path, contents: Data(version.utf8),
                    attributes: [.posixPermissions: 0o755])
            }
            try? FileManager.default.removeItem(at: opt)
            try FileManager.default.createSymbolicLink(at: opt, withDestinationURL: keg(version))
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func aVersionedPathBecomesTheOneThatSurvivesAnUpgrade() throws {
        let prefix = try Prefix()
        defer { prefix.remove() }
        try prefix.install("1.0.0")
        let registered = InstalledBinary.stable(prefix.keg("1.0.0").appending(path: "libexec/usaged"))
        #expect(registered.path == prefix.opt.appending(path: "libexec/usaged").path)

        // brew upgrade: a new keg, the link moved, the old keg deleted.
        try prefix.install("1.1.0")
        try FileManager.default.removeItem(at: prefix.keg("1.0.0"))
        #expect(FileManager.default.contents(atPath: registered.path) == Data("1.1.0".utf8))
        // The new version registers the same name, so nothing is repointed.
        #expect(
            InstalledBinary.stable(prefix.keg("1.1.0").appending(path: "libexec/usaged")).path
                == registered.path)
    }

    @Test func onlyAKegWithItsLinkIsRenamed() throws {
        let prefix = try Prefix()
        defer { prefix.remove() }
        try prefix.install("1.0.0")
        try FileManager.default.removeItem(at: prefix.opt)
        for path in [
            prefix.keg("1.0.0").appending(path: "libexec/usaged").path,
            "/Applications/AgentUsage.app/Contents/MacOS/usaged", "/usr/local/bin/usaged", "/Cellar/x",
        ] {
            #expect(InstalledBinary.stable(URL(fileURLWithPath: path)).path == path)
        }
    }

    @Test func theEngineBesideTheCommandIsTheOneItRegisters() throws {
        let prefix = try Prefix()
        defer { prefix.remove() }
        try prefix.install("1.0.0")
        let command = InstalledBinary.stable(prefix.keg("1.0.0").appending(path: "libexec/agent-usage"))
        let engine = prefix.opt.appending(path: "libexec/usaged")
        #expect(InstalledBinary.sibling("usaged", of: command)?.path == engine.path)
        #expect(InstalledBinary.sibling("usage-tui", of: command) == nil)
        #expect(LaunchAgentInstaller.engineBinary(sibling: engine) == engine)
    }

    /// `mise run daemon -- install` runs .build/debug/usage-cli, with a debug
    /// usaged right beside it.
    @Test func aBuildDirectoryIsNotAnInstall() throws {
        let build = FileManager.default.temporaryDirectory
            .appending(path: "checkout-\(UUID().uuidString)/.build/debug")
        defer { try? FileManager.default.removeItem(at: build.deletingLastPathComponent().deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: build.appending(path: "usaged").path, contents: Data(),
            attributes: [.posixPermissions: 0o755])
        #expect(InstalledBinary.sibling("usaged", of: build.appending(path: "usage-cli")) == nil)
    }

    @Test func theRunningProgramIsAFileNotAWord() throws {
        let own = try #require(InstalledBinary.current())
        #expect(own.path.hasPrefix("/"))
        #expect(FileManager.default.isExecutableFile(atPath: own.path))
        #expect(BuildIdentity.of(binary: own) == BuildIdentity.running())
    }

    @Test func theNameTypedIsTheNameInTheHints() {
        #expect(CommandName.name(argument: "/opt/homebrew/bin/usage-cli") == "usage-cli")
        #expect(CommandName.name(argument: "agent-usage") == "agent-usage")
        #expect(CommandName.name(argument: "/x/xctest") == "agent-usage")
        #expect(CommandName.name(argument: nil) == "agent-usage")
    }
}

@Suite struct InstallWatchTests {
    @Test func aNewBuildRestartsOnlyOnceItHasSettled() {
        var watch = InstallWatch(running: "A")
        #expect(watch.note(.build("A")) == .stay)
        #expect(watch.note(.build("B")) == .stay)
        #expect(watch.note(.build("B")) == .restart)
    }

    @Test func anUnreadableOrUnknownBuildIsNotANewOne() {
        var watch = InstallWatch(running: "A")
        var unknown = InstallWatch(running: nil)
        for _ in 0..<10 {
            #expect(watch.note(.build(nil)) == .stay)
            #expect(unknown.note(.build("B")) == .stay)
        }
        // A look that couldn't tell starts the count over.
        #expect(watch.note(.build("B")) == .stay)
        #expect(watch.note(.build(nil)) == .stay)
        #expect(watch.note(.build("B")) == .stay)
    }

    @Test func anUpgradesGapIsNotAnUninstall() {
        var watch = InstallWatch(running: "A")
        for _ in 0..<4 { #expect(watch.note(.missing) == .stay) }
        #expect(watch.note(.build("A")) == .stay)
        for _ in 0..<4 { #expect(watch.note(.missing) == .stay) }
        #expect(watch.note(.missing) == .retire)
    }

    @Test func onlyAnInstalledEngineLaunchdRunsIsWatched() throws {
        let packaged = URL(fileURLWithPath: "/opt/homebrew/opt/agent-usage/libexec/usaged")
        let app = URL(fileURLWithPath: "/Applications/AgentUsage.app/Contents/MacOS/usaged")
        #expect(InstallWatch.watched(own: packaged, registered: packaged) == packaged)
        #expect(InstallWatch.watched(own: app, registered: app) == app)
        #expect(InstallWatch.watched(own: packaged, registered: app) == nil)
        #expect(InstallWatch.watched(own: packaged, registered: nil) == nil)
        #expect(InstallWatch.watched(own: app, registered: nil) == nil)

        // A checkout's build is replaced by every `mise run bundle`.
        let repo = FileManager.default.temporaryDirectory.appending(path: "watch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: repo) }
        try FileManager.default.createDirectory(
            at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        let built = repo.appending(path: "AgentUsage.app/Contents/MacOS/usaged")
        #expect(InstallWatch.watched(own: built, registered: built) == nil)
    }

    /// The least a file needs to name its build: a 64-bit header and `LC_UUID`.
    private static func program(build: UInt8) -> Data {
        let header: [UInt32] = [MH_MAGIC_64, UInt32(CPU_TYPE_ARM64), 0, UInt32(MH_EXECUTE), 1, 24, 0, 0]
        let command: [UInt32] = [UInt32(LC_UUID), 24]
        return (header + command).reduce(into: Data()) { data, word in
            withUnsafeBytes(of: word) { data.append(contentsOf: $0) }
        } + Data(repeating: build, count: 16)
    }

    /// The app disappeared: only the very same build, installed somewhere
    /// else, is the app having been moved.
    @Test func onlyTheSameBuildElsewhereIsAMove() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "moved-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func app(_ folder: String, build: UInt8?) throws -> URL {
            let app = root.appending(path: "\(folder)/AgentUsage.app")
            let programs = app.appending(path: "Contents/MacOS")
            try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
            if let build {
                try Self.program(build: build).write(to: programs.appending(path: "AgentUsage"))
            }
            return app
        }
        let home = root.appending(path: "Applications/AgentUsage.app")
        let binary = home.appending(path: "Contents/MacOS/AgentUsage")
        let kept = try app("Old", build: 1)
        let hollow = try app("Hollow", build: nil)
        let trashed = try app(".Trash", build: 2)
        let watch = InstallWatch(running: BuildIdentity.of(
            binary: trashed.appending(path: "Contents/MacOS/AgentUsage")))
        #expect(watch.movedApp(from: binary, among: []) == nil)
        #expect(watch.movedApp(from: binary, among: [home, kept, hollow, trashed]) == nil)

        let moved = try app("Elsewhere", build: 2)
        #expect(watch.movedApp(from: binary, among: [home, kept, hollow, trashed, moved]) == moved)
        // Itself is not somewhere else, and an unknown build matches nothing.
        #expect(watch.movedApp(
            from: moved.appending(path: "Contents/MacOS/AgentUsage"), among: [moved]) == nil)
        #expect(InstallWatch(running: nil).movedApp(from: binary, among: [hollow, moved]) == nil)
    }

    // MARK: - The agent an app leaves behind

    private static let app = URL(fileURLWithPath: "/Applications/AgentUsage.app/Contents/MacOS/AgentUsage")

    @Test func onlyAnAgentIntoThisBundleWhoseFileIsGoneIsLeftBehind() {
        func leaves(_ target: String?, exists: Bool = false) -> Bool {
            InstallWatch.leavesBehind(
                target: target.map { URL(fileURLWithPath: $0) }, app: Self.app, exists: { _ in exists })
        }
        #expect(leaves("/Applications/AgentUsage.app/Contents/MacOS/usaged"))
        #expect(!leaves("/Applications/AgentUsage.app/Contents/MacOS/usaged", exists: true))
        #expect(!leaves(nil))
        for other in [
            "/opt/homebrew/opt/agent-usage/libexec/usaged",
            "/Users/someone/Applications/AgentUsage.app/Contents/MacOS/usaged",
            "/Applications/AgentUsage.app.old/Contents/MacOS/usaged",
            "/Applications/AgentUsage.app.old/AgentUsage.app/Contents/MacOS/usaged",
            "/Applications/AgentUsage.app/../Other.app/Contents/MacOS/usaged",
        ] {
            #expect(!leaves(other), "\(other)")
        }
        // A program in no bundle has no engine of its own to speak for.
        let bare = URL(fileURLWithPath: "/usr/local/bin/AgentUsage")
        #expect(!InstallWatch.leavesBehind(target: bare, app: bare, exists: { _ in false }))
    }

    /// The app and its engine may both leave at the same moment.
    @Test func leavingTwiceIsLeavingOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "leave-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plist = folder.appending(path: "agent.plist")
        // Nothing is installed at this path, whatever this Mac has.
        let binary = folder.appending(path: "AgentUsage.app/Contents/MacOS/AgentUsage")
        let engine = binary.deletingLastPathComponent().appending(path: "usaged")
        let bootout = ["bootout", "gui/\(getuid())/\(LaunchAgentInstaller.label)"]
        func register(_ target: URL) throws {
            try LaunchAgentInstaller.plistData(binary: target).write(to: plist)
        }

        // The second one arrives between the first one's two steps.
        try register(engine)
        var asked: [[String]] = []
        var second: Bool?
        let first = LaunchAgentInstaller.uninstallLeftBehind(byApp: binary, plist: plist) { arguments in
            asked.append(arguments)
            second = LaunchAgentInstaller.uninstallLeftBehind(byApp: binary, plist: plist) { late in
                asked.append(late)
                return (0, "")
            }
            return (0, "")
        }
        #expect(first)
        #expect(second == false)
        #expect(asked == [bootout])
        #expect(!FileManager.default.fileExists(atPath: plist.path))

        // The second one had looked before the first one acted: launchd no
        // longer knows the service (113), and nothing comes of it.
        LaunchAgentInstaller.uninstall(plist: plist) { arguments in
            #expect(arguments == bootout)
            return (113, "Could not find service")
        }
        #expect(!FileManager.default.fileExists(atPath: plist.path))

        // Registered elsewhere meanwhile: read right before, so left alone.
        try register(folder.appending(path: "New/AgentUsage.app/Contents/MacOS/usaged"))
        let elsewhere = LaunchAgentInstaller.uninstallLeftBehind(byApp: binary, plist: plist) { arguments in
            Issue.record("launchctl was asked: \(arguments)")
            return (0, "")
        }
        #expect(!elsewhere)
        #expect(FileManager.default.fileExists(atPath: plist.path))
    }

    /// A move macOS wasn't told of ends like an uninstall. Opening the moved
    /// app is a claim with no agent there, and that installs it again.
    @Test func theAgentComesBackWithTheAppThatWasMoved() {
        let moved = URL(fileURLWithPath: "/Users/someone/Applications/AgentUsage.app/Contents/MacOS/usaged")
        #expect(LaunchAgentInstaller.ensureAction(
            allowed: true, resolvedBinary: moved, installedTarget: nil, targetExists: false,
            loaded: false, publishedHost: "daemon", publishedVersion: "1.0.0",
            currentVersion: "1.0.0", intent: .claim) == .install)
    }
}
