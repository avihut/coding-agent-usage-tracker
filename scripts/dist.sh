#!/bin/zsh
# Builds the universal app (so it runs on Intel too) and, by default, a copy to
# carry to another Mac of YOUR OWN: signed with a timestamp, zipped, and
# verified to survive the round trip. Deliberately writes to dist/ rather than
# re-signing the AgentUsage.app the dev loop launches.
# A real signing identity is REQUIRED (CODESIGN_REQUIRE_IDENTITY): an ad-hoc
# build is fine on the machine that built it, nowhere else.
#
#   scripts/dist.sh                    → dist/AgentUsage-<version>.zip
#   scripts/dist.sh --assemble <dir>   → <dir>/AgentUsage.app, nothing else
#
# The zip is never published: every app before the first .dmg release takes a
# release's zip for its own next version. What strangers download is
# package-app.sh's disk image, which starts from --assemble.
set -euo pipefail

ROOT="${0:A:h:h}"
DIST="$ROOT/dist"
APP="$DIST/AgentUsage.app"
ASSEMBLE_ONLY=""
if [[ "${1:-}" == "--assemble" ]]; then
    APP="${2:?usage: dist.sh [--assemble <dir>]}/AgentUsage.app"
    ASSEMBLE_ONLY=1
fi
# AppIdentity.swift is the ONE version source — the plist is stamped from it,
# never trusted (it drifted two releases behind when it was hand-maintained,
# and the updater verifies downloaded bundles by this key).
VERSION=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' \
    "$ROOT/Sources/UsageCore/AppIdentity.swift")
ZIP="$DIST/AgentUsage-$VERSION.zip"

# The caller's word wins when it says something, an empty string included:
# package-app.sh builds ad-hoc, without Apple's timestamp server, for CI.
export CODESIGN_TIMESTAMP="${CODESIGN_TIMESTAMP-1}"
export CODESIGN_REQUIRE_IDENTITY="${CODESIGN_REQUIRE_IDENTITY-1}"

# Fail on a missing identity now, not after three universal builds.
"$ROOT/scripts/sign.sh" --which

# The SDK, the way the linker reads it: bundle.sh says why.
SDK_LINK=(-Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$(xcrun --show-sdk-path)")
swift build -c release --product AgentUsage --arch arm64 --arch x86_64 --package-path "$ROOT" "${SDK_LINK[@]}"
swift build -c release --product usaged --arch arm64 --arch x86_64 --package-path "$ROOT" "${SDK_LINK[@]}"
swift build -c release --product usage-cli --arch arm64 --arch x86_64 --package-path "$ROOT" "${SDK_LINK[@]}"

# Asked, not assumed: Swift 6.4's build system moved universal products, and
# the old path left this script failing after three builds.
PRODUCTS=$(swift build -c release --arch arm64 --arch x86_64 --package-path "$ROOT" --show-bin-path)
"$ROOT/scripts/linked-sdk.sh" "$PRODUCTS/"{AgentUsage,usaged,usage-cli}

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/Support/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy \
    -c "Set :CFBundleShortVersionString $VERSION" \
    -c "Set :CFBundleVersion $VERSION" \
    "$APP/Contents/Info.plist"
cp "$PRODUCTS/AgentUsage" "$APP/Contents/MacOS/AgentUsage"
# The daemon and the query CLI ride inside the bundle — same layout as
# bundle.sh, same one-installed-copy reasoning — and each inner binary is
# signed before the outer bundle seals over it.
cp "$PRODUCTS/usaged" "$APP/Contents/MacOS/usaged"
"$ROOT/scripts/sign.sh" "$APP/Contents/MacOS/usaged"
cp "$PRODUCTS/usage-cli" "$APP/Contents/MacOS/usage-cli"
"$ROOT/scripts/sign.sh" "$APP/Contents/MacOS/usage-cli"
"$ROOT/scripts/icon.sh"
cp "$ROOT/.build/icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# The vendors' own logos, for the app only: the SVG files, and nothing else
# that lies there (a link, a .DS_Store). No folder, no logos: the app then
# draws its characters (docs/HARNESSES.md, "Logos").
if [[ -d "$ROOT/Support/Logos" ]]; then
    LOGOS_TO="${APP:A}/Contents/Resources" # --assemble may name a relative folder
    (cd "$ROOT/Support" && find Logos -type f -name '*.svg' -print0 | cpio -0pdm --quiet "$LOGOS_TO")
fi
"$ROOT/scripts/sign.sh" "$APP"

if [[ -n "$ASSEMBLE_ONLY" ]]; then
    echo "Assembled: $APP"
    exit 0
fi

rm -f "$ZIP"
# ditto, not zip: it round-trips bundle metadata and the signature intact.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# Prove the archive still holds a valid signature before handing it over —
# a broken one is invisible until it fails on the other machine.
VERIFY=$(mktemp -d)
trap 'rm -rf "$VERIFY"' EXIT
ditto -x -k "$ZIP" "$VERIFY"
codesign --verify --deep --strict "$VERIFY/AgentUsage.app"
BUNDLED=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' \
    "$VERIFY/AgentUsage.app/Contents/Info.plist")
if [[ "$BUNDLED" != "$VERSION" ]]; then
    echo "Version mismatch: bundle says $BUNDLED, AppIdentity says $VERSION" >&2
    exit 1
fi
file "$VERIFY/AgentUsage.app/Contents/MacOS/AgentUsage" | sed 's/^[^:]*: //'

echo "Wrote: $ZIP"
shasum -a 256 "$ZIP"
