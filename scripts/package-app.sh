#!/usr/bin/env bash
# Builds what strangers install: AgentUsage-<version>.dmg, universal, signed
# with a Developer ID, checked by Apple (notarized) and carrying the proof
# (stapled) — and the Homebrew cask that points at it.
#
#   scripts/package-app.sh                 the real thing. Uploads the app to
#                                          Apple's notary service, nowhere else
#   scripts/package-app.sh --unnotarized   CI's: ad-hoc, or signed by
#                                          $CODESIGN_RELEASE_IDENTITY; nothing
#                                          leaves the machine
#   scripts/package-app.sh --cask <dmg>    only the cask, for that image
#
#   → dist/AgentUsage-<version>.dmg, dist/agent-usage-app.rb
#
# Publishes nothing: publish.sh attaches the image to a GitHub release, and
# release.yml copies the cask to the tap. Why on the maintainer's Mac and not
# in CI: docs/WORKFLOW.md, "Releasing the app".
#
# NEVER a .zip: every app before the first image takes any zip on a release
# for its own next version (docs/WORKFLOW.md, Distribution).
set -euo pipefail
cd "$(dirname "$0")/.."

notary_profile=agent-usage-notary # what scripts/notary-login.sh saves

identity=Sources/UsageCore/AppIdentity.swift
constant() { sed -n "s/.*static let $1 = \"\\(.*\\)\".*/\\1/p" "$identity"; }
version=$(constant version)
repository=$(constant repository)
[ -n "$version" ] && [ -n "$repository" ] || {
    echo "package-app: cannot read the version or the repository from $identity" >&2
    exit 1
}

write_cask() { # <dmg>
    local sha256
    sha256=$(shasum -a 256 "$1" | cut -d' ' -f1)
    mkdir -p dist
    sed -e "s|@REPOSITORY@|$repository|" -e "s|@VERSION@|$version|" -e "s|@SHA256@|$sha256|" \
        packaging/agent-usage-app.rb >dist/agent-usage-app.rb
}

mode=${1:-}
case "$mode" in
--cask)
    [ -f "${2:-}" ] || {
        echo "usage: package-app.sh --cask <dmg>" >&2
        exit 2
    }
    write_cask "$2"
    echo "Wrote dist/agent-usage-app.rb"
    exit 0
    ;;
--unnotarized) ;;
"")
    # Every refusal now, not after three universal builds.
    signer=$(CODESIGN_RELEASE=1 scripts/sign.sh --which | sed -n 's/^identity: //p') || {
        echo "package-app: no Developer ID Application certificate — docs/WORKFLOW.md, Releasing the app" >&2
        exit 1
    }
    # Whose image verify-app.sh must find at the end: the team of the
    # certificate it is signed with. Compared there, printed nowhere.
    APPLE_TEAM_ID=$(sed -nE 's/^Developer ID Application: .*\(([A-Z0-9]{10})\)$/\1/p' <<<"$signer")
    [ -n "$APPLE_TEAM_ID" ] || {
        echo "package-app: the release certificate's name doesn't end in a team id — give CODESIGN_RELEASE_IDENTITY its full name" >&2
        exit 1
    }
    export APPLE_TEAM_ID
    xcrun notarytool history --keychain-profile "$notary_profile" >/dev/null 2>&1 || {
        echo "package-app: Apple's notary service doesn't know this Mac — run: mise run notary-login" >&2
        exit 1
    }
    ;;
*)
    echo "usage: package-app.sh [--unnotarized | --cask <dmg>]" >&2
    exit 2
    ;;
esac

image=dist/AgentUsage-$version.dmg
# Under .build, and gone at the end: a stray bundle carries the installed
# app's identifier, and LaunchServices would offer it to the launch agent.
stage=.build/package-app
trap 'rm -rf "$stage"' EXIT
rm -rf "$stage" "$image" dist/agent-usage-app.rb
mkdir -p "$stage/root" dist

export CODESIGN_RELEASE=1
if [ "$mode" = --unnotarized ]; then
    export CODESIGN_RELEASE_IDENTITY=${CODESIGN_RELEASE_IDENTITY:--}
    export CODESIGN_TIMESTAMP="" CODESIGN_REQUIRE_IDENTITY=""
else
    export CODESIGN_TIMESTAMP=1 CODESIGN_REQUIRE_IDENTITY=1
fi

notarize() { # <file>
    local answer=$stage/notary.json id status
    echo "Asking Apple to check $(basename "$1") (minutes, usually)…"
    xcrun notarytool submit "$1" --keychain-profile "$notary_profile" \
        --wait --timeout 2h --output-format json >"$answer" || true
    status=$(plutil -extract status raw -o - "$answer" 2>/dev/null) || status="no answer"
    [ "$status" = Accepted ] && return 0
    echo "package-app: Apple said '$status' about $(basename "$1")" >&2
    if id=$(plutil -extract id raw -o - "$answer" 2>/dev/null); then
        xcrun notarytool log "$id" --keychain-profile "$notary_profile" >&2 || true
    fi
    exit 1
}

scripts/dist.sh --assemble "$stage/root"
app=$stage/root/AgentUsage.app

# The app first, then the image around it: the ticket has to be stapled INSIDE
# the image, because the app is what a person keeps — copied out by hand, by
# Homebrew or by the app's own updater — and it must open with no network.
if [ "$mode" != --unnotarized ]; then
    ditto -c -k --keepParent "$app" "$stage/submission.zip"
    notarize "$stage/submission.zip"
    xcrun stapler staple "$app"
fi

ln -s /Applications "$stage/root/Applications"
hdiutil create -quiet -volname "Agent Usage" -srcfolder "$stage/root" \
    -fs HFS+ -format UDZO "$image"
scripts/sign.sh "$image"
if [ "$mode" = --unnotarized ]; then
    scripts/verify-app.sh "$image"
else
    notarize "$image"
    xcrun stapler staple "$image"
    scripts/verify-app.sh "$image" --notarized
fi
write_cask "$image"

echo "Wrote $image ($(du -h "$image" | cut -f1 | tr -d ' ')) and dist/agent-usage-app.rb"
