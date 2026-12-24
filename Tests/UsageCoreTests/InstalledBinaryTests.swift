import Foundation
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
}
