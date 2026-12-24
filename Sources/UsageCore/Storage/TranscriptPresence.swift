import Darwin
import Foundation

/// Is a transcript the last scan knew really gone? Only when the system says
/// that very path doesn't exist, under a root that can be listed: a walk that
/// merely didn't meet it — an unreadable folder, a volume that isn't mounted,
/// a walk cut short — proves nothing.
enum TranscriptPresence {
    /// A root absent this long was removed, not unmounted. Until then its
    /// cache stands as last saved, titles included; it can't stand forever.
    static let missingRootGrace: TimeInterval = 30 * 86400

    /// Whether transcripts the walk didn't meet may be judged at all. Asked
    /// AFTER the walk, so a root lost half-way counts as lost. `lastScan` is
    /// the cache file's mtime: nothing is saved while the root is away.
    static func canJudge(root: URL, lastScan: Date?, now: Date) -> Bool {
        if let directory = opendir(root.path) {
            closedir(directory)
            return true
        }
        guard errno == ENOENT, let lastScan else { return false }
        return now.timeIntervalSince(lastScan) >= missingRootGrace
    }

    static func isGone(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) != 0 else { return false }
        return errno == ENOENT || errno == ENOTDIR
    }
}
