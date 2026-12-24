#!/bin/zsh
# Signs a binary with a stable, machine-local identity. SPM ad-hoc signs by
# default, and an ad-hoc identity changes with every build — a real
# certificate keeps the app's identity constant across rebuilds (launchd job,
# updater's codesign verification, Gatekeeper's memory of the bundle).
#
# No identity is hardcoded here: whoever clones the repo signs with their own.
# EVERYDAY builds resolve one in this order:
#   1. $CODESIGN_IDENTITY — explicit. Put it in mise.local.toml (git-ignored;
#      see mise.local.toml.example) to pin one identity for this checkout.
#   2. Auto-discovery — the first codesigning identity in the login keychain,
#      preferring "Apple Development" > "Mac Developer" > "Developer ID
#      Application" (a free Apple ID in Xcode yields the first kind). Developer
#      ID comes LAST: it is what a release is signed with, and a dev build that
#      carried it would be the released app as far as macOS can tell.
#   3. Ad-hoc ("-"), with a warning. Fine for a local dev build; refused when
#      CODESIGN_REQUIRE_IDENTITY=1 (dist.sh sets it — never ship ad-hoc).
# A RELEASE build (CODESIGN_RELEASE=1, set by package-app.sh) takes only a
# Developer ID Application certificate, ignores $CODESIGN_IDENTITY — that pins
# the everyday one — and turns the hardened runtime on, with no entitlements.
# $CODESIGN_RELEASE_IDENTITY names another ("-" is ad-hoc): for a Mac holding
# several, and for CI, which has none.
#
#   scripts/sign.sh --which        print the resolved identity and how it was found
#                                  (exit 1 if ad-hoc and CODESIGN_REQUIRE_IDENTITY is set)
#   scripts/sign.sh <binary>       sign (CODESIGN_TIMESTAMP=1 adds a secure timestamp)
set -euo pipefail

resolve_identity() {
    local list kind match
    local -a kinds
    if [[ -n "${CODESIGN_RELEASE:-}" ]]; then
        if [[ -n "${CODESIGN_RELEASE_IDENTITY:-}" ]]; then
            RESOLVED="$CODESIGN_RELEASE_IDENTITY"
            SOURCE='$CODESIGN_RELEASE_IDENTITY'
            return
        fi
        kinds=("Developer ID Application")
    elif [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
        RESOLVED="$CODESIGN_IDENTITY"
        SOURCE='$CODESIGN_IDENTITY'
        return
    else
        kinds=("Apple Development" "Mac Developer" "Developer ID Application")
    fi
    list=$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -nE 's/^ *[0-9]+\) [0-9A-F]+ "(.*)"$/\1/p') || true
    for kind in "${kinds[@]}"; do
        match=$(printf '%s\n' "$list" | grep -F -m1 "$kind: ") || true
        if [[ -n "$match" ]]; then
            RESOLVED="$match"
            SOURCE="login keychain (security find-identity)"
            return
        fi
    done
    RESOLVED="-"
    SOURCE="none found — ad-hoc"
}

RESOLVED=""
SOURCE=""
resolve_identity

if [[ "${1:-}" == "--which" ]]; then
    echo "identity: $RESOLVED"
    echo "source:   $SOURCE"
    if [[ "$RESOLVED" == "-" ]]; then
        if [[ -n "${CODESIGN_RELEASE:-}" ]]; then
            # Ad-hoc by name is CI's choice; ad-hoc for want of a certificate
            # is not a release.
            [[ "${CODESIGN_RELEASE_IDENTITY:-}" == "-" ]] && exit 0
            echo "hint:     a release needs a Developer ID Application certificate:"
            echo "          docs/WORKFLOW.md → Releasing the app."
            exit 1
        fi
        echo "hint:     Xcode → Settings → Accounts → Manage Certificates → + Apple Development,"
        echo "          or set CODESIGN_IDENTITY (mise.local.toml). See docs/WORKFLOW.md → Signing."
        # Lets dist.sh fail fast, before its universal builds, not after.
        [[ -n "${CODESIGN_REQUIRE_IDENTITY:-}" ]] && exit 1
    fi
    exit 0
fi

BINARY="${1:?usage: sign.sh <path-to-binary> | --which}"

if [[ -n "${CODESIGN_RELEASE:-}" && "$RESOLVED" == "-" && -z "${CODESIGN_RELEASE_IDENTITY:-}" ]]; then
    echo "sign.sh: no Developer ID Application certificate in the keychain, and a release takes" >&2
    echo "         nothing else. docs/WORKFLOW.md → Releasing the app." >&2
    exit 1
fi
if [[ "$RESOLVED" == "-" ]]; then
    if [[ -n "${CODESIGN_REQUIRE_IDENTITY:-}" ]]; then
        echo "sign.sh: no code-signing identity found and this build refuses ad-hoc." >&2
        echo "         Add an Apple Development certificate in Xcode (Settings → Accounts →" >&2
        echo "         Manage Certificates) or set CODESIGN_IDENTITY. docs/WORKFLOW.md → Signing." >&2
        exit 1
    fi
    if [[ -z "${CODESIGN_RELEASE:-}" ]]; then
        echo "sign.sh: no code-signing identity found — ad-hoc signing $(basename "$BINARY")." >&2
        echo "         Fine for a local build; run 'mise run identity' for a stable one." >&2
    fi
fi

# A secure timestamp keeps the signature valid after the certificate expires
# (they last a year). Opt-in: the dev loop re-signs constantly and shouldn't
# need Apple's timestamp server to be reachable. It leaves the designated
# requirement untouched. Ad-hoc signatures cannot carry one.
flags=(--force --sign "$RESOLVED")
if [[ -n "${CODESIGN_TIMESTAMP:-}" && "$RESOLVED" != "-" ]]; then
    flags+=(--timestamp)
fi
# Notarization refuses code without it. A disk image isn't code that runs.
if [[ -n "${CODESIGN_RELEASE:-}" && "$BINARY" != *.dmg ]]; then
    flags+=(--options runtime)
fi
codesign "${flags[@]}" "$BINARY"
codesign --display --verbose=2 "$BINARY" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier)' || true
