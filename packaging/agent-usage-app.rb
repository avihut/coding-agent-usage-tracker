cask "agent-usage-app" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/@REPOSITORY@/releases/download/v#{version}/AgentUsage-#{version}.dmg"
  name "Agent Usage"
  desc "Coding agents' plan limits, forecasts and costs in the menu bar"
  homepage "https://github.com/@REPOSITORY@"

  depends_on macos: :sequoia

  app "AgentUsage.app"

  # Never `launchctl:` — Homebrew runs it on upgrades too, and the launch agent
  # may belong to the command line tools. The engine takes its own agent away
  # once its app is gone. And `signal:`, not `quit:`: quitting by Apple event
  # makes macOS ask whether the terminal may control the app. On an upgrade
  # neither runs: the app sees the new version and restarts itself.
  uninstall signal: [["TERM", "io.github.avihut.AgentUsage"]]

  zap trash: [
    "~/Library/Application Support/io.github.avihut.AgentUsage",
    "~/Library/Caches/io.github.avihut.AgentUsage",
    "~/Library/Preferences/io.github.avihut.AgentUsage.plist",
  ]

  caveats <<~EOS
    Open Agent Usage from Applications once: it appears in the menu bar and
    sets up the background engine that reads your limits (a launch agent).

    Uninstalling removes the engine too, within a few minutes. Your settings
    and history stay; `--zap` deletes them, also for the command line tools.
  EOS
end
