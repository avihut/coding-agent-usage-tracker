#!/usr/bin/env bash
# Is this disk image fit to hand to a stranger? Reads it and changes nothing.
#
#   scripts/verify-app.sh <dmg>                universal, whole, hardened,
#                                              entitled to nothing, right version
#   scripts/verify-app.sh <dmg> --notarized    and this Mac's own Gatekeeper
#                                              says so, as for a download
#
# package-app.sh runs it on what it built; release.yml runs it, with
# --notarized, on what a release really carries.
set -euo pipefail
cd "$(dirname "$0")/.."

image=${1:-}
[ -f "$image" ] || {
    echo "usage: verify-app.sh <dmg> [--notarized]" >&2
    exit 2
}
notarized=${2:-}

work=$(mktemp -d)
mount=$work/mount
cleanup() {
    hdiutil detach -quiet "$mount" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
fail() {
    echo "verify-app: $1" >&2
    exit 1
}

version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/UsageCore/AppIdentity.swift)
bundle_id=$(sed -n 's/.*static let bundleID = "\(.*\)".*/\1/p' Sources/UsageCore/AppIdentity.swift)
[ "$(basename "$image")" = "AgentUsage-$version.dmg" ] ||
    fail "$(basename "$image") is not AgentUsage-$version.dmg, the one name the updater and the cask look for"

mkdir "$mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$image"
[ "$(readlink "$mount/Applications")" = /Applications ] || fail "no Applications shortcut beside the app"
# Judged as a copy, because a copy is what a person runs.
app=$work/AgentUsage.app
ditto "$mount/AgentUsage.app" "$app"

codesign --verify --deep --strict "$app" || fail "the signature is broken"
plist() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }
[ "$(plist CFBundleShortVersionString)" = "$version" ] || fail "the bundle says $(plist CFBundleShortVersionString), not $version"
[ "$(plist CFBundleIdentifier)" = "$bundle_id" ] || fail "the bundle is $(plist CFBundleIdentifier), not $bundle_id"
for name in AgentUsage usaged usage-cli; do
    binary=$app/Contents/MacOS/$name
    [ "$(lipo -archs "$binary" | tr ' ' '\n' | sort | tr '\n' ' ')" = "arm64 x86_64 " ] ||
        fail "$name is not universal"
    codesign --display --verbose=2 "$binary" 2>&1 | grep -E '^CodeDirectory .*flags=.*runtime' >/dev/null ||
        fail "$name was signed without the hardened runtime"
    # Entitled to nothing (spec §10), which also rules out get-task-allow: a
    # debugger's key, and Apple refuses to notarize it.
    entitlements=$(codesign --display --entitlements - --xml "$binary" 2>/dev/null)
    [ -z "$entitlements" ] || fail "$name carries entitlements: $entitlements"
done

if [ "$notarized" = --notarized ]; then
    xcrun stapler validate "$image" >/dev/null || fail "no ticket is stapled to the image"
    xcrun stapler validate "$app" >/dev/null || fail "no ticket is stapled to the app"
    # As a browser would leave it: Gatekeeper only judges what carries this.
    mark="0081;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)"
    cp "$image" "$work/download.dmg"
    xattr -w com.apple.quarantine "$mark" "$work/download.dmg"
    xattr -w com.apple.quarantine "$mark" "$app"
    image_says=$(spctl --assess --type open --context context:primary-signature --verbose=2 "$work/download.dmg" 2>&1) ||
        fail "Gatekeeper refuses the image: $image_says"
    app_says=$(spctl --assess --type execute --verbose=2 "$app" 2>&1) ||
        fail "Gatekeeper refuses the app: $app_says"
    for says in "$image_says" "$app_says"; do
        grep -F 'source=Notarized Developer ID' <<<"$says" >/dev/null ||
            fail "accepted, but not as a notarized app: $says"
    done
fi

echo "verify-app: $(basename "$image") is whole${notarized:+ and notarized}"
