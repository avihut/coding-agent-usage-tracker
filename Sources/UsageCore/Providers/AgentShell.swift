import Foundation

/// Whether an agent or a CI run, and not a person, started this program. Some
/// of them give their commands a real terminal, so that alone proves nobody.
public enum AgentShell {
    /// No vendor's: what several agents set, and every CI service.
    private static let general = ["AI_AGENT", "AGENT", "CI"]

    public static func variables(
        of providers: [any UsageProvider] = HarnessResolution.standardProviders()
    ) -> [String] {
        general + providers.flatMap(\.agentShellVariables)
    }

    /// Set at all, to whatever value: in doubt it was an agent.
    public static func isAgent(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        variables().contains { environment[$0] != nil }
    }
}
