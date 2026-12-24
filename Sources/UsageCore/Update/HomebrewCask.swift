import Foundation

/// Whether Homebrew installed this copy of the app. If it did, `brew upgrade`
/// is what updates it, and the app must not: two updaters of one bundle leave
/// Homebrew believing in a version that is no longer there.
///
/// Homebrew says so itself: beside its record of a cask it keeps a link to
/// the app it placed, `<prefix>/Caskroom/<cask>/<version>/AgentUsage.app` →
/// `/Applications/AgentUsage.app`. Reading that link needs no marker of ours
/// and covers an app Homebrew adopted (`brew install --adopt`).
public enum HomebrewCask {
    public static let token = "agent-usage-app"
    public static let upgradeCommand = "brew upgrade --cask \(token)"

    /// The two prefixes Homebrew supports. An app has no PATH to ask for
    /// another; a cask under one is updated by the app, as a download is.
    public static let prefixes = ["/opt/homebrew", "/usr/local"]

    public static func placed(_ bundleURL: URL, prefixes: [String] = HomebrewCask.prefixes) -> Bool {
        let bundle = InstalledBinary.real(bundleURL).path
        return prefixes.contains { prefix in
            let room = URL(fileURLWithPath: prefix).appending(path: "Caskroom/\(token)")
            let versions = (try? FileManager.default.contentsOfDirectory(atPath: room.path)) ?? []
            return versions.contains { version in
                let link = room.appending(path: version).appending(path: bundleURL.lastPathComponent)
                // A link, not a bundle: mid-upgrade Homebrew parks the old
                // app itself here.
                guard (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil
                else { return false }
                return InstalledBinary.real(link).path == bundle
            }
        }
    }
}
