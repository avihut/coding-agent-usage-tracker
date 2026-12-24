import Foundation

/// The app's own defaults domain, from whichever process asks. Inside
/// AgentUsage.app `.standard` IS that domain, and a suite named after your own
/// bundle id is Foundation-nonsense (nil). Everywhere else — a packaged
/// `usaged` or `agent-usage`, a dev build — `.standard` is a domain named after
/// the PROCESS, so anything written there (the sticky `daemonAutoInstall`
/// opt-out was, through 0.103.0) is read by nobody.
public enum AppDefaults {
    public static func open() -> UserDefaults {
        if Bundle.main.bundleIdentifier == AppIdentity.bundleID { return .standard }
        return UserDefaults(suiteName: AppIdentity.bundleID) ?? .standard
    }
}
