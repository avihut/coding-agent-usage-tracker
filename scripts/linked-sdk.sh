#!/usr/bin/env bash
# Do these programs record the SDK that built them, and still open on the
# oldest macOS we promise? Reads them and changes nothing.
#
#   scripts/linked-sdk.sh <binary>...
#
# macOS draws an app in the look of the SDK its binary records, and says
# nothing when that one is old: docs/WORKFLOW.md, "The linked SDK". Run by
# bundle.sh and dist.sh on what they built, every processor's half of it.
set -euo pipefail

[ $# -gt 0 ] || {
    echo "usage: linked-sdk.sh <binary>..." >&2
    exit 2
}
fail() {
    echo "linked-sdk: $1" >&2
    exit 1
}

building=$(xcrun --show-sdk-version)
oldest=$(plutil -extract LSMinimumSystemVersion raw "$(dirname "$0")/../Support/Info.plist")
for binary in "$@"; do
    archs=$(lipo -archs "$binary")
    for arch in $archs; do
        build=$(vtool -arch "$arch" -show-build "$binary")
        sdk=$(awk '$1 == "sdk" {print $2}' <<<"$build")
        minos=$(awk '$1 == "minos" {print $2}' <<<"$build")
        name="$(basename "$binary") ($arch)"
        [ "${sdk%%.*}" = "${building%%.*}" ] ||
            fail "$name records SDK ${sdk:-none}, not the $building that is building: macOS draws an app in the look of the SDK it records"
        [ "$minos" = "$oldest" ] ||
            fail "$name needs macOS ${minos:-?}, Info.plist promises $oldest"
    done
done
