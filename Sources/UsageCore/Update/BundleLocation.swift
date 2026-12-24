import Foundation

/// Whether a copy of the app is somewhere it can stay. One in the Trash isn't.
///
/// Opened straight from its disk image, or from Downloads — where macOS runs a
/// downloaded app from a randomized read-only path of its own ("App
/// Translocation") — the app works, but its path is gone once the image is
/// ejected or the app quits. Anything registered under such a path is left
/// pointing at nothing: the launch agent, the login item. And there is no
/// bundle there an update could replace.
public enum BundleLocation {
    /// True for a copy on a read-only volume, which the first two cases are.
    /// The path check covers the second by name, should a macOS mount it
    /// differently.
    public static func isTemporary(_ url: URL) -> Bool {
        // The kernel's word for the mount this path is on. Not Foundation's
        // `volumeIsReadOnlyKey`: it called the sealed system volume writable
        // (2026-12-25, macOS 27.3, measured), so it can't be trusted about a
        // mount as unusual as a translocated app's.
        isTemporary(url, isOnReadOnlyVolume: { url in
            var mount = statfs()
            return statfs(url.path, &mount) == 0 && mount.f_flags & UInt32(MNT_RDONLY) != 0
        })
    }

    static func isTemporary(_ url: URL, isOnReadOnlyVolume: (URL) -> Bool) -> Bool {
        !Set(url.pathComponents).isDisjoint(with: ["AppTranslocation", ".Trash", ".Trashes"])
            || isOnReadOnlyVolume(url)
    }

    /// The app bundle a file sits in, or nil: `…/X.app` for
    /// `…/X.app/Contents/MacOS/usaged`.
    public static func enclosingApp(of url: URL) -> URL? {
        let parts = url.pathComponents
        guard let index = parts.lastIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...index])))
    }

    /// An installed app: not a checkout's own build, and not a copy that can't
    /// stay where it is.
    public static func isInstalled(_ app: URL) -> Bool {
        InstallKind.detect(bundleURL: app) == .standaloneApp && !isTemporary(app)
    }

    /// The installed app a file belongs to, or nil.
    static func installedApp(of url: URL) -> URL? {
        enclosingApp(of: url).flatMap { isInstalled($0) ? $0 : nil }
    }
}
