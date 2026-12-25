#!/usr/bin/env bash
# Lives with the app's disk image for a few minutes, as a stranger would:
# opened from the wrong place, installed with Homebrew, upgraded, kept beside
# the command line tools, uninstalled, then installed by hand and updated by
# its own button. For a machine that has never had the app and is thrown away
# afterwards — CI's. It builds two versions, trusts a certificate it makes for
# itself and takes over the real launch agent, so anywhere else it refuses.
#
#   scripts/test-app-package.sh
#
# What it can't prove, because it takes Apple's word: that the released image
# is notarized, and that macOS opens it without a warning. release.yml's `app`
# job asks for the first; docs/WORKFLOW.md, Releasing the app, has the rest.
set -euo pipefail
cd "$(dirname "$0")/.."

refuse() {
    echo "test-app-package: $1 — it replaces the installed app and the running engine" >&2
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
installed=/Applications/AgentUsage.app
engine=$installed/Contents/MacOS/usaged
tap=avihut/app-test
next=99.0.0
# Seconds between two looks at the installed file, read once as the app and the
# engine start. Long for the ones Homebrew upgrades: a new build has to be seen
# twice, so they restart no sooner than 9 s after it lands (a look may come a
# tenth late), and `unmark` has to finish before that. The upgrade step checks
# that it did.
looks=10
# Whatever the variables say, never where somebody lives with the app.
for trace in "$installed" "$plist" "$HOME/Applications/AgentUsage.app" "$(dirname "$digest")"; do
    [ ! -e "$trace" ] || refuse "this Mac already has Agent Usage ($trace)"
done
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1

work=$(mktemp -d)
server=""
cleanup() {
    [ -z "$server" ] || kill "$server" 2>/dev/null || true
    hdiutil detach -quiet "$work/mount" 2>/dev/null || true
}
trap cleanup EXIT

step() { printf '\n== %s\n' "$1"; }
target() { plutil -extract ProgramArguments.0 raw "$plist" 2>/dev/null; }
engine_pid() { launchctl print "gui/$(id -u)/$label" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1; }
app_pid() { pgrep -x AgentUsage | head -1; }
fail() {
    printf '✗ %s\n' "$1" >&2
    echo "launch agent: $(target || echo none); app: $(app_pid || echo none); engine: $(engine_pid || echo none)" >&2
    launchctl print "gui/$(id -u)/$label" 2>&1 | head -30 >&2 || true
    if [ -e "$work/feed.log" ]; then
        echo "the update feed was asked:" >&2
        cat "$work/feed.log" >&2
        echo "the engine says: $(plutil -extract appUpdate json -o - "$digest" 2>&1)" >&2
    fi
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
targets() { [ "$(target)" = "$1" ]; }
gone() { [ ! -e "$plist" ] && ! launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; }
running() { [ -n "$(app_pid)" ]; }
engine_runs() { [ -n "$(engine_pid)" ]; }
quit_by_itself() { [ -z "$(app_pid)" ]; }
replaced() { [ -n "$("$1")" ] && [ "$("$1")" != "$2" ]; } # <engine_pid|app_pid> <before>
version_is() { [ "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist" 2>/dev/null)" = "$1" ]; }
stop_app() {
    pkill -x AgentUsage || true
    wait_for 20 "the app quits" quit_by_itself
}
# Homebrew marks what a cask installs as downloaded, and Gatekeeper refuses to
# open a marked app Apple hasn't checked. The released one is checked.
unmark() { xattr -dr com.apple.quarantine "$installed" 2>/dev/null || true; }

step "a certificate of this machine's own, so two builds are signed by one signer"
# Ad-hoc won't do: an ad-hoc app can't vouch for its successor (SignerPin).
signer="Agent Usage CI"
keychain=$work/signing.keychain-db
password=$(uuidgen)
cat >"$work/certificate.cnf" <<CNF
[req]
distinguished_name = name
x509_extensions = usage
prompt = no
[name]
CN = $signer
[usage]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -config "$work/certificate.cnf" \
    -keyout "$work/key.pem" -out "$work/certificate.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/certificate.pem" \
    -name "$signer" -passout "pass:$password" -out "$work/identity.p12"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings "$keychain" # never locks itself
security unlock-keychain -p "$password" "$keychain"
security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
# In front of the ones already searched; the paths come back quoted.
others=()
while IFS= read -r line; do
    line=${line#"${line%%[![:space:]]*}"}
    others+=("$(tr -d '"' <<<"$line")")
done < <(security list-keychains -d user)
security list-keychains -d user -s "$keychain" ${others[@]+"${others[@]}"}
sudo security add-trusted-cert -d -r trustRoot -p codeSign -k /Library/Keychains/System.keychain "$work/certificate.pem"
export CODESIGN_RELEASE_IDENTITY=$signer

step "two versions of the image"
identity=Sources/UsageCore/AppIdentity.swift
version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$identity")
rm -rf dist
scripts/package-app.sh --unnotarized
cp dist/agent-usage-app.rb "$work/$version.rb"
sed -i '' "s/static let version = \"$version\"/static let version = \"$next\"/" "$identity"
scripts/package-app.sh --unnotarized
cp dist/agent-usage-app.rb "$work/$next.rb"
[ -z "$(find dist -name '*.zip')" ] || fail "a .zip was built: every app before the first image would take it for its own update"
image() { echo "$PWD/dist/AgentUsage-$1.dmg"; }

defaults write "$domain" installWatchSeconds -float "$looks"

step "opened from the disk image: it runs, and registers nothing"
mkdir "$work/mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/mount" "$(image "$version")"
open "$work/mount/AgentUsage.app"
wait_for 30 "the app runs" running
sleep 15 # an installed copy has registered its engine well before this
gone || fail "it registered an engine at $(target), which is gone once the image is ejected"
stop_app
hdiutil detach -quiet "$work/mount"

step "installed with Homebrew: the app sets up its own engine"
brew tap-new --no-git "$tap" >/dev/null
casks=$(brew --repository "$tap")/Casks
formulae=$(brew --repository "$tap")/Formula
mkdir -p "$casks" "$formulae"
cask=$casks/agent-usage-app.rb
write_cask() { # <version>
    sed -E "s|^  url .*|  url \"file://$(image "$1")\"|" "$work/$1.rb" >"$cask"
}
cp "$work/$version.rb" "$cask"
brew style "$cask"
write_cask "$version"
brew install --cask "$tap/agent-usage-app"
unmark
open "$installed"
wait_for 60 "the engine is the app's" targets "$engine"
[ "$(plutil -extract AssociatedBundleIdentifiers.0 raw "$plist")" = "$domain" ] || fail "System Settings can't tell whose engine it is"
wait_for 60 "the engine publishes its digest" test -s "$digest"

step "upgraded with Homebrew: the app and the engine restart into the new version"
wait_for 60 "the engine runs" engine_runs
app_before=$(app_pid)
engine_before=$(engine_pid)
# For the ones the upgrade starts: the last upgrade by Homebrew, so no more
# need to look slowly. The two running now read theirs when they started.
looks=3
defaults write "$domain" installWatchSeconds -float "$looks"
write_cask "$next"
brew upgrade --cask "$tap/agent-usage-app"
unmark
[ "$(app_pid)" = "$app_before" ] && [ "$(engine_pid)" = "$engine_before" ] ||
    fail "the upgrade's restart came before unmark had finished"
version_is "$next" || fail "Homebrew did not install $next"
wait_for 90 "a new app process" replaced app_pid "$app_before"
wait_for 90 "a new engine process" replaced engine_pid "$engine_before"
targets "$engine" || fail "the upgrade moved the engine to $(target)"

step "beside the command line tools: one engine, and each survives the other leaving"
# The tools as package-cli.sh lays them out, from the binaries at hand: their
# own test is test-package.sh. This one needs no dashboard.
tools=$work/agent-usage-$next
mkdir "$tools"
cp "$installed/Contents/MacOS/usage-cli" "$tools/agent-usage"
cp "$engine" "$tools/usaged"
printf '#!/bin/sh\nexit 0\n' >"$tools/usage-tui"
chmod +x "$tools/usage-tui"
tar -czf "$work/tools.tar.gz" -C "$work" "agent-usage-$next"
sed -e "s|@REPOSITORY@|avihut/agent-usage|" -e "s|@VERSION@|$next|" -e "s|@URL@|file://$work/tools.tar.gz|" \
    -e "s|@SHA256@|$(shasum -a 256 "$work/tools.tar.gz" | cut -d' ' -f1)|" \
    packaging/agent-usage.rb >"$formulae/agent-usage.rb"
opt=$(brew --prefix)/opt/agent-usage/libexec/usaged
brew install "$tap/agent-usage"
targets "$engine" || fail "installing the tools moved the engine to $(target)"
brew uninstall "$tap/agent-usage"
sleep $((looks * 7))
targets "$engine" || fail "removing the tools took the app's engine with them"

brew install "$tap/agent-usage"
agent-usage daemon install
targets "$opt" || fail "asked to, the tools did not take the engine over"
stop_app
open "$installed"
wait_for 60 "opening the app takes the engine back" targets "$engine"

step "the app uninstalled: it quits, its engine leaves, the tools carry on"
brew uninstall --cask "$tap/agent-usage-app"
[ ! -e "$engine" ] || fail "Homebrew left the app behind"
wait_for 20 "the app quits" quit_by_itself
wait_for 120 "the launch agent goes with it" gone
"$opt" ensure
targets "$opt" || fail "the tools did not set up their own engine"
brew uninstall "$tap/agent-usage"
wait_for 120 "and that one leaves with the tools" gone

step "installed by hand, updated by its own button"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/mount" "$(image "$version")"
ditto "$work/mount/AgentUsage.app" "$installed"
hdiutil detach -quiet "$work/mount"
port=8931
mkdir "$work/feed"
cp "$(image "$next")" "$work/feed/"
cat >"$work/feed/latest.json" <<JSON
{"tag_name": "v$next", "html_url": "http://localhost:$port/", "published_at": "2026-12-24T00:00:00Z",
 "assets": [{"name": "AgentUsage-$next.dmg", "size": 1,
             "browser_download_url": "http://localhost:$port/AgentUsage-$next.dmg"}]}
JSON
python3 -m http.server "$port" --bind localhost --directory "$work/feed" >"$work/feed.log" 2>&1 &
server=$!
# The engine asks once, as it starts, and then not for six hours.
wait_for 60 "the update feed answers" curl -fsS -o /dev/null "http://localhost:$port/latest.json"
defaults write "$domain" updateFeedURL "http://localhost:$port/latest.json"
open "$installed" --args --install-update
wait_for 30 "the app runs" running
app_before=$(app_pid)
wait_for 180 "the button's update is in place" version_is "$next"
wait_for 60 "the app came back as the new version" replaced app_pid "$app_before"
codesign --verify --deep --strict "$installed" || fail "the updated app's signature is broken"
[ -z "$(find /Applications -maxdepth 1 -name '.AgentUsage-staged-*')" ] || fail "the update left its staging copy behind"

step "moved to another folder, an older copy lying around: it reopens as itself"
wait_for 60 "the engine is the app's" targets "$engine"
older=$work/older/AgentUsage.app
moved=$HOME/Applications/AgentUsage.app
mkdir -p "$(dirname "$older")" "$(dirname "$moved")"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/mount" "$(image "$version")"
ditto "$work/mount/AgentUsage.app" "$older"
hdiutil detach -quiet "$work/mount"
mv "$installed" "$moved"
# Finder tells macOS where an app went; `mv` doesn't.
register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$register" -f "$older" "$moved"
runs_from() { [ "$(ps -o comm= -p "$(app_pid)")" = "$1/Contents/MacOS/AgentUsage" ]; }
wait_for 120 "the app reopens from its new place" runs_from "$moved"
wait_for 120 "and brings its engine along" targets "$moved/Contents/MacOS/usaged"

step "dragged to the Trash: app and engine leave, and the older copy stays shut"
mv "$moved" "$HOME/.Trash/AgentUsage-$next.app"
wait_for 120 "the launch agent goes with it" gone
wait_for 120 "and the app quits" quit_by_itself
sleep 5 # a reopening takes under a second
quit_by_itself || fail "removing the app opened the older copy"

printf '\ntest-app-package: installed, upgraded, updated and removed cleanly\n'
