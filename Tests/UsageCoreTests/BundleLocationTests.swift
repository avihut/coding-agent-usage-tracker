import Foundation
import Testing

@testable import UsageCore

/// Where a copy of the app may register things from.
@Suite("BundleLocation")
struct BundleLocationTests {
    @Test("a disk image, a translocated copy and the Trash are temporary; a folder is not")
    func temporary() {
        let installed = URL(fileURLWithPath: "/Applications/AgentUsage.app")
        #expect(!BundleLocation.isTemporary(installed, isOnReadOnlyVolume: { _ in false }))
        #expect(BundleLocation.isTemporary(installed, isOnReadOnlyVolume: { _ in true }))
        for path in [
            "/private/var/folders/x/T/AppTranslocation/1/d/AgentUsage.app",
            "/Users/someone/.Trash/AgentUsage.app",
        ] {
            #expect(BundleLocation.isTemporary(
                URL(fileURLWithPath: path), isOnReadOnlyVolume: { _ in false }))
        }
    }

    @Test("the volume check reads the volume, and a missing file is not read-only")
    func realVolumes() {
        // The system's own volume is sealed: read-only on every supported Mac.
        #expect(BundleLocation.isTemporary(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")))
        #expect(!BundleLocation.isTemporary(FileManager.default.temporaryDirectory))
        #expect(!BundleLocation.isTemporary(URL(fileURLWithPath: "/nonexistent/AgentUsage.app")))
    }

    @Test("a file knows the app it sits in")
    func enclosing() {
        let engine = URL(fileURLWithPath: "/Applications/AgentUsage.app/Contents/MacOS/usaged")
        #expect(BundleLocation.enclosingApp(of: engine)?.path == "/Applications/AgentUsage.app")
        #expect(BundleLocation.enclosingApp(of: URL(fileURLWithPath: "/usr/local/bin/usaged")) == nil)
    }

    @Test("a checkout's own build is not an installed app")
    func installed() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "location-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "AgentUsage.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(BundleLocation.isInstalled(app))

        try FileManager.default.createDirectory(
            at: root.appending(path: ".git"), withIntermediateDirectories: true)
        #expect(!BundleLocation.isInstalled(app))
    }
}
