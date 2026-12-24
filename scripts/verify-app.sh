#!/usr/bin/env bash
# Is this disk image fit to hand to a stranger? Reads it and changes nothing.
#
#   scripts/verify-app.sh <dmg>                universal, whole, hardened,
#                                              entitled to nothing, right version
#   scripts/verify-app.sh <dmg> --notarized    and signed by OUR team, and this
#                                              Mac's own Gatekeeper says so, as
#                                              for a download
#
# package-app.sh runs it on what it built; release.yml runs it, with
# --notarized, on what a release really carries.
#
# Notarized only says that Apple knows the signer, not that it is us: anyone
# with a developer account can have an app notarized. So --notarized wants our
# team in $APPLE_TEAM_ID — read from the certificate by package-app.sh, from a
# repository secret by release.yml — and compares it without ever printing it.
set -euo pipefail
cd "$(dirname "$0")/.."

image=${1:-}
[ -f "$image" ] || {
    echo "usage: verify-app.sh <dmg> [--notarized]" >&2
    exit 2
}
notarized=${2:-}

if [ "$notarized" = --notarized ]; then
    [ -n "${APPLE_TEAM_ID:-}" ] || {
        echo "verify-app: APPLE_TEAM_ID is not set, so nobody can say whose app this is." >&2
        echo "            On GitHub it is a repository secret: docs/WORKFLOW.md, Releasing the app." >&2
        exit 1
    }
    # Its shape too: it becomes part of a requirement below.
    [[ "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || {
        echo "verify-app: APPLE_TEAM_ID is not a team id (ten capital letters and digits): docs/WORKFLOW.md, Releasing the app" >&2
        exit 1
    }
fi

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

# A Developer ID Application certificate, issued by Apple, to our team.
ours() { # <file>
    codesign --verify --strict -R="anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$APPLE_TEAM_ID\"" \
        "$1" 2>/dev/null
}
not_ours="is not signed by the team in APPLE_TEAM_ID. If the secret is right, somebody else's app is on this release: take the release down. If it is wrong, correct it (docs/WORKFLOW.md, Releasing the app)"

version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/UsageCore/AppIdentity.swift)
bundle_id=$(sed -n 's/.*static let bundleID = "\(.*\)".*/\1/p' Sources/UsageCore/AppIdentity.swift)
[ "$(basename "$image")" = "AgentUsage-$version.dmg" ] ||
    fail "$(basename "$image") is not AgentUsage-$version.dmg, the one name the updater and the cask look for"

# Before it is even opened.
if [ "$notarized" = --notarized ]; then
    ours "$image" || fail "the image $not_ours"
fi

mkdir "$mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$image"
[ "$(readlink "$mount/Applications")" = /Applications ] || fail "no Applications shortcut beside the app"
# Judged as a copy, because a copy is what a person runs.
app=$work/AgentUsage.app
ditto "$mount/AgentUsage.app" "$app"

codesign --verify --deep --strict "$app" || fail "the signature is broken"
if [ "$notarized" = --notarized ]; then
    ours "$app" || fail "the app $not_ours"
fi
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
    if [ "$notarized" = --notarized ]; then
        ours "$binary" || fail "$name $not_ours"
    fi
done

if [ "$notarized" = --notarized ]; then
    xcrun stapler validate "$image" >/dev/null || fail "no ticket is stapled to the image"
    xcrun stapler validate "$app" >/dev/null || fail "no ticket is stapled to the app"
    # As a browser would leave it: Gatekeeper only judges what carries this.
    mark="0081;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)"
    cp "$image" "$work/download.dmg"
    xattr -w com.apple.quarantine "$mark" "$work/download.dmg"
    xattr -w com.apple.quarantine "$mark" "$app"
    # Level 1: its reason. Level 2 adds the signer's name, and these answers
    # end up in a public log when they are bad.
    image_says=$(spctl --assess --type open --context context:primary-signature --verbose=1 "$work/download.dmg" 2>&1) ||
        fail "Gatekeeper refuses the image: $image_says"
    app_says=$(spctl --assess --type execute --verbose=1 "$app" 2>&1) ||
        fail "Gatekeeper refuses the app: $app_says"
    for says in "$image_says" "$app_says"; do
        grep -F 'source=Notarized Developer ID' <<<"$says" >/dev/null ||
            fail "accepted, but not as a notarized app: $says"
    done
fi

echo "verify-app: $(basename "$image") is whole${notarized:+ and notarized}"
