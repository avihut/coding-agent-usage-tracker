import Darwin
import Foundation
import MachO

/// Where this copy of the tools is installed, as launchd and the other tools
/// should name it.
public enum InstalledBinary {
    /// The running executable under its lasting name. Never `argv[0]`: typed
    /// from `PATH` that is the bare word "usaged", which as a file URL means
    /// "usaged in whatever folder the person is standing in". Nor
    /// `Bundle.main`: inside AgentUsage.app that bundle is the APP, and its
    /// executable is not promised to be the tool that asked.
    public static func current() -> URL? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return stable(real(URL(fileURLWithPath: path)))
    }

    /// A tool installed beside this one, or nil. A SwiftPM build directory is
    /// not an install: `mise run daemon -- install` must register the app's
    /// engine, never a debug build the next `swift build` rewrites.
    public static func sibling(_ name: String, of executable: URL? = current()) -> URL? {
        guard let executable, !executable.pathComponents.contains(".build") else { return nil }
        let url = executable.deletingLastPathComponent().appending(path: name)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Homebrew keeps each version in its own directory and deletes the old
    /// one on upgrade; `<prefix>/opt/<formula>` always points at the installed
    /// one. A path inside `<prefix>/Cellar/<formula>/<version>/` therefore
    /// becomes `<prefix>/opt/<formula>/…`, whichever version asked. Any other
    /// path — and a keg with no `opt` link — is its own lasting name.
    public static func stable(_ url: URL) -> URL {
        let parts = url.pathComponents
        guard let cellar = parts.lastIndex(of: "Cellar"), parts.count > cellar + 3 else { return url }
        let lasting = parts[..<cellar] + ["opt", parts[cellar + 1]] + parts[(cellar + 3)...]
        let candidate = URL(fileURLWithPath: NSString.path(withComponents: Array(lasting)))
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : url
    }

    /// Every symlink resolved. `realpath`, because Foundation's own resolver
    /// rewrites `/private/tmp` to `/tmp`, which is not a name `stable` or a
    /// comparison should have to know about.
    static func real(_ url: URL) -> URL {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }
}
