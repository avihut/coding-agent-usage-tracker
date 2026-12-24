import Darwin
import Foundation
import UsageCore

/// `agent-usage` with nothing after it, and `agent-usage tui …`: the terminal
/// dashboard, a separate program installed beside this one. The process is
/// REPLACED, so the terminal, signals and the exit code are the dashboard's.
enum Dashboard {
    /// Returns only when the dashboard could not be started, with the reason.
    static func open(_ arguments: [String]) -> String {
        guard let binary = InstalledBinary.sibling("usage-tui") else {
            return "the dashboard (usage-tui) isn't installed beside this command — "
                + "in a source checkout, run `mise run tui`"
        }
        var argv: [UnsafeMutablePointer<CChar>?] = ([binary.path] + arguments).map { strdup($0) }
        argv.append(nil)
        execv(binary.path, argv)
        return "cannot start \(binary.path): \(String(cString: strerror(errno)))"
    }

    /// Whether a person is at both ends: a script or a pipe that runs the
    /// bare command gets the usage text, never a full-screen program.
    static var hasTerminal: Bool {
        isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
    }
}
