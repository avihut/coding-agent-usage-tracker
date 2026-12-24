import Foundation

/// What a PACKAGED engine does when its own file changes under it. Inside the
/// app, every launch converges the agent (`EnsureIntent.claim`); a package has
/// no such moment: `brew upgrade` swaps the binary and `brew uninstall`
/// deletes it without running anything of ours, and a face's `ensure` leaves
/// a live engine alone. So the engine looks for itself.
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
        /// Another build is installed: exit, and launchd starts it.
        case restart
        /// The package is gone: take the launch agent away too.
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

    /// The path to watch, or nil when this engine isn't a package's: one in
    /// an app bundle belongs to the app, and one launchd wasn't told to run
    /// (a terminal, `run-isolated`) must not touch the agent.
    public static func watched(own: URL?, registered: URL?) -> URL? {
        guard let own, let registered, own.path == registered.path,
              !own.pathComponents.contains(where: { $0.hasSuffix(".app") })
        else { return nil }
        return own
    }
}
