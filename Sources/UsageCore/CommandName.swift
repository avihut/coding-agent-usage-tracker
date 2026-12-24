import Foundation

/// The name the person typed, for the hints a command prints. `agent-usage`
/// is the command; `usage-cli`, its name through 0.103.0, is the same binary
/// and stays for the scripts and status lines that call it.
public enum CommandName {
    public static let primary = "agent-usage"
    public static let current = name(argument: CommandLine.arguments.first)

    static func name(argument: String?) -> String {
        let typed = argument.map { URL(fileURLWithPath: $0).lastPathComponent }
        return typed == "usage-cli" ? "usage-cli" : primary
    }
}
