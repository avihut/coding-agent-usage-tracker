import Foundation

/// What an INSTALLED program does when its own file changes under it. Whoever
/// swaps or deletes it runs nothing of ours: `brew upgrade`, `brew uninstall`,
/// a person dragging the app to the Trash. And a face's `ensure` leaves a live
/// engine alone. So the program looks for itself — the engine, the command
/// line package's or the app's, and the app.
///
/// Never a checkout's own build: `mise run bundle` replaces that bundle
/// without meaning to restart anything, and `mise run app` converges the agent
/// by launching (`EnsureIntent.claim`).
///
/// Pure: the owner supplies each look, and acts on the verdict.
public struct InstallWatch: Sendable {
    public enum Look: Equatable, Sendable {
        /// Nothing at the registered path.
        case missing
        /// The build found there; nil when it can't be read.
        case build(String?)
    }

    public enum Verdict: Equatable, Sendable {
        case stay
        /// Another build is installed: make way for it. An engine exits, and
        /// launchd starts the new one; the app opens the new one itself.
        case restart
        /// It was uninstalled: both take the launch agent that pointed into it
        /// away too, then the engine exits and the app quits.
        case retire
    }

    public static let interval: TimeInterval = 60
    /// Shortens the look for a drill, as `updateFeedURL` does for the updater.
    public static let intervalOverrideKey = "installWatchSeconds"
    /// A new build must be seen twice — never act on a file mid-copy.
    static let looksToRestart = 2
    /// An upgrade or a reinstall has the path missing for a moment; five
    /// looks in a row is an uninstall.
    static let looksToRetire = 5

    private let running: String?
    private var changed = 0
    private var missing = 0

    public init(running: String?) {
        self.running = running
    }

    public mutating func note(_ look: Look) -> Verdict {
        switch look {
        case .missing:
            missing += 1
            changed = 0
            return missing >= Self.looksToRetire ? .retire : .stay
        case .build(let onDisk):
            missing = 0
            // An unknown build is never a mismatch (`BuildIdentity`).
            guard let onDisk, let running, onDisk != running else {
                changed = 0
                return .stay
            }
            changed += 1
            return changed >= Self.looksToRestart ? .restart : .stay
        }
    }

    public static func look(at binary: URL) -> Look {
        FileManager.default.fileExists(atPath: binary.path)
            ? .build(BuildIdentity.of(binary: binary)) : .missing
    }

    /// The path an engine watches, or nil: one launchd wasn't told to run (a
    /// terminal, `run-isolated`) must not touch the agent, and one in an app
    /// bundle watches only when that app is installed (`watchedApp`).
    public static func watched(own: URL?, registered: URL?) -> URL? {
        guard let own, let registered, own.path == registered.path else { return nil }
        guard BundleLocation.enclosingApp(of: own) != nil else { return own }
        return watchedApp(executable: own)
    }

    /// The path the app itself watches: its executable, when it is installed —
    /// not a checkout's build, not opened from a disk image.
    public static func watchedApp(executable: URL?) -> URL? {
        guard let executable, BundleLocation.installedApp(of: executable) != nil else { return nil }
        return executable
    }

    /// Where the app at `binary` went, when it was moved rather than removed:
    /// the installed copy, among those macOS knows, that is this very build.
    /// Any other copy is one the person kept or forgot, and taking the app
    /// away must not open it. No build to compare is no answer.
    public func movedApp(from binary: URL, among apps: [URL]) -> URL? {
        guard let running else { return nil }
        let own = BundleLocation.enclosingApp(of: binary)?.standardizedFileURL.path
        return apps.first { app in
            app.standardizedFileURL.path != own && BundleLocation.isInstalled(app)
                && BuildIdentity.of(
                    binary: app.appending(path: "Contents/MacOS/\(binary.lastPathComponent)")) == running
        }
    }

    /// Whether the launch agent, aimed at `target`, is one the app at `binary`
    /// leaves behind: its target is inside THIS bundle, and gone. An engine
    /// takes its own agent away, but only one that runs — and an app can go to
    /// the Trash before launchd has started its engine, or while it is down;
    /// launchd would then try to start a missing file for ever. The command
    /// line package's agent, another copy's, or one whose file is still there
    /// is never ours to take.
    public static func leavesBehind(
        target: URL?, app binary: URL,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> Bool {
        guard let target, let app = BundleLocation.enclosingApp(of: binary) else { return false }
        // By component: `AgentUsage.app.old` begins with the same letters.
        return target.standardizedFileURL.pathComponents
            .starts(with: app.standardizedFileURL.pathComponents) && !exists(target)
    }

    /// Seconds between looks, the drill's override included.
    public static func interval(defaults: UserDefaults) -> TimeInterval {
        let override = defaults.double(forKey: intervalOverrideKey)
        return override > 0 ? override : interval
    }
}
