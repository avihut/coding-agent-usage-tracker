import Darwin
import Foundation

/// Whether a person reads what this command prints. An agent that runs it can
/// have a real terminal too, and nothing it was shown counts as shown.
public struct CommandAudience: Sendable, Equatable {
    /// Stdin, stdout and stderr, every one of them.
    var areTerminals: Bool
    /// Nobody watches a job in the background.
    var isInForeground: Bool
    var environment: [String: String]
    public var columns: Int

    public static func current() -> CommandAudience {
        var size = winsize()
        let isSized = ioctl(STDERR_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0
        return CommandAudience(
            areTerminals: [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO].allSatisfy { isatty($0) == 1 },
            isInForeground: tcgetpgrp(STDIN_FILENO) == getpgrp(),
            environment: ProcessInfo.processInfo.environment, columns: isSized ? Int(size.ws_col) : 80)
    }

    public var isPerson: Bool {
        guard areTerminals, isInForeground, let term = environment["TERM"], !term.isEmpty, term != "dumb"
        else { return false }
        return !AgentShell.isAgent(environment)
    }

    // MARK: - The notice about saved resets

    /// Nouns and flags whose output is for a program, whoever started it.
    private static let quietNouns: Set<String> = ["prompt", "transcript", "headroom", "get"]
    private static let quietFlags: Set<String> = ["--json", "--raw", "--check", "--digest", "--tmux"]

    /// Whether the notice may follow this command's own output.
    public func mayRead(noticeAfter arguments: [String]) -> Bool {
        guard isPerson, let noun = arguments.first else { return false }
        return !Self.quietNouns.contains(noun) && Self.quietFlags.isDisjoint(with: arguments)
    }
}

extension SavedResetsNotice {
    /// The whole of it for a terminal, with the way out of it below.
    public func terminalText(columns: Int, command: String = CommandName.current) -> String {
        let width = min(max(columns, 20), 80)
        let names = accounts.compactMap(\.name)
        let paragraphs = [names.isEmpty ? nil : "For \(names.joined(separator: ", ")).", text]
        let body = paragraphs.compactMap(\.self).flatMap { Self.wrap($0, width: width) }
        return "\u{1B}[1m\(Self.wrap(title, width: width).joined(separator: "\n"))\u{1B}[0m\n"
            + body.joined(separator: "\n") + "\n\nTurn it off:  \(command) resets off\n"
    }

    static func wrap(_ text: String, width: Int) -> [String] {
        text.split(separator: " ").reduce(into: [String]()) { lines, word in
            if let last = lines.last, last.count + 1 + word.count <= width {
                lines[lines.count - 1] = "\(last) \(word)"
            } else {
                lines.append(String(word))
            }
        }
    }
}
