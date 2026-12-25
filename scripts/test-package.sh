#!/usr/bin/env bash
# Installs the command line package with Homebrew and lives with it for a
# minute: engine registered, upgraded, uninstalled. For a machine that has
# never had the app — CI's. It registers the real launch agent, so anywhere
# else it would replace the person's own engine, and refuses.
#
#   scripts/test-package.sh     after scripts/package-cli.sh
set -euo pipefail
cd "$(dirname "$0")/.."

refuse() {
    echo "test-package: $1 — it installs a package and replaces the running engine" >&2
    exit 1
}
# GITHUB_ACTIONS alone proves nothing: tools that run workflows locally set it,
# and so does a runner on somebody's own Mac.
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] ||
    refuse "only on one of GitHub's own machines"

label=io.github.avihut.usaged
domain=io.github.avihut.AgentUsage
plist=$HOME/Library/LaunchAgents/$label.plist
digest="$HOME/Library/Application Support/$domain/live-state.json"
tap=avihut/package-test
# Whatever the variables say, never where somebody lives with the app.
for trace in /Applications/AgentUsage.app "$plist" "$HOME/Applications/AgentUsage.app" "$(dirname "$digest")"; do
    [ ! -e "$trace" ] || refuse "this Mac already has Agent Usage ($trace)"
done
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1

step() { printf '\n== %s\n' "$1"; }
fail() {
    printf '✗ %s\n' "$1" >&2
    agent-usage daemon status >&2 || true
    launchctl print "gui/$(id -u)/$label" 2>&1 | head -40 >&2 || true
    exit 1
}
# wait_for <seconds> <what> <command…>
wait_for() {
    local budget=$1 what=$2
    shift 2
    for ((second = 0; second < budget; second++)); do
        if "$@" >/dev/null 2>&1; then
            echo "ok: $what (${second}s)"
            return 0
        fi
        sleep 1
    done
    fail "$what — not within ${budget}s"
}
engine_pid() { launchctl print "gui/$(id -u)/$label" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1; }
engine_replaced() { [ -n "$(engine_pid)" ] && [ "$(engine_pid)" != "$1" ]; }
gone() { [ ! -e "$plist" ] && ! launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; }

step "install from a tap, as a person would"
brew tap-new --no-git "$tap" >/dev/null
formula=$(brew --repository "$tap")/Formula/agent-usage.rb
sed -E "s|^  url .*|  url \"file://$PWD/$(echo dist/agent-usage-*-macos.tar.gz)\"|" dist/agent-usage.rb >"$formula"
brew style "$formula"
brew install "$tap/agent-usage"
brew test "$tap/agent-usage"
opt=$(brew --prefix)/opt/agent-usage/libexec/usaged

step "with no engine yet, every face says so"
[ "$(agent-usage tui --status)" = "usage: engine offline" ] || fail "the tmux line without an engine"
code=0
agent-usage limits || code=$?
[ "$code" = 13 ] || fail "limits without a digest: exit $code, not 13"

step "the engine registers under a path that survives upgrades"
defaults write "$domain" installWatchSeconds -float 2
(cd / && agent-usage daemon install)
[ "$(plutil -extract ProgramArguments.0 raw "$plist")" = "$opt" ] || fail "launchd was pointed at $(plutil -extract ProgramArguments.0 raw "$plist")"
wait_for 60 "the engine publishes its digest" test -s "$digest"
wait_for 30 "the engine answers on its socket" bash -c 'agent-usage daemon status 2>&1 | grep -q "^\[agent-usage\] socket: " && ! agent-usage daemon status 2>&1 | grep -q "no listener"'
agent-usage daemon status
[ -x "$(dirname "$opt")/usage-cli" ] || fail "no usage-cli beside the engine (status lines look for it there)"

step "an upgrade: the engine restarts into the new build by itself"
before=$(engine_pid)
keg=$(cd "$(brew --prefix)/opt/agent-usage" && pwd -P)
next=$(dirname "$keg")/99.0.0
cp -R "$keg" "$next"
swift build -c debug --product usaged
cp "$(swift build -c debug --show-bin-path)/usaged" "$next/libexec/usaged.new"
mv -f "$next/libexec/usaged.new" "$next/libexec/usaged"
ln -sfn "../Cellar/agent-usage/99.0.0" "$(brew --prefix)/opt/agent-usage"
rm -rf "$keg"
wait_for 60 "a new engine process" engine_replaced "$before"
sleep 12
after=$(engine_pid)
[ -n "$after" ] || fail "the new engine did not stay up"
[ "$(plutil -extract ProgramArguments.0 raw "$plist")" = "$opt" ] || fail "the upgrade changed the registered path"

step "an uninstall: the launch agent goes with the package"
brew uninstall --force "$tap/agent-usage"
[ ! -e "$opt" ] || fail "brew left $opt behind"
wait_for 60 "the launch agent removes itself" gone

step "the opt-out holds"
brew install "$tap/agent-usage"
agent-usage daemon install
agent-usage daemon uninstall
# launchd answers a bootout before the engine has finished leaving.
wait_for 30 "daemon uninstall takes the agent away" gone
[ "$(defaults read "$domain" daemonAutoInstall)" = 0 ] || fail "the opt-out was not saved where the engine reads it"
said=$("$opt" ensure 2>&1) || true
grep -q "auto-install disabled" <<<"$said" || fail "ensure ignored the opt-out: $said"
gone || fail "ensure brought the agent back"

printf '\ntest-package: installed, upgraded and removed cleanly\n'
