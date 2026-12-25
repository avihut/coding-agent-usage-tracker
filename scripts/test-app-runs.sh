#!/usr/bin/env bash
# Does the app in this disk image run on THIS macOS? Copies it out, has it
# draw its pictures from an invented digest, and looks at them.
#
#   scripts/test-app-runs.sh <dmg> [<folder for the pictures>]
#
# CI runs it on macOS 15, the oldest one the app promises, with the image that
# the newest one built (docs/WORKFLOW.md, "The linked SDK"): a binary's own
# numbers only say that it may be opened there. A snapshot run registers
# nothing and quits by itself.
set -euo pipefail
cd "$(dirname "$0")/.."

image=${1:-}
[ -f "$image" ] || {
    echo "usage: test-app-runs.sh <dmg> [<folder for the pictures>]" >&2
    exit 2
}
work=$(mktemp -d)
pictures=${2:-$work/pictures}
cleanup() {
    hdiutil detach -quiet "$work/mount" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
fail() {
    echo "test-app-runs: $1" >&2
    exit 1
}
# macOS has no `timeout`. The alarm outlives the exec and ends the program.
within() { perl -e 'alarm shift; exec @ARGV or die "$ARGV[0]: $!\n"' "$@"; }

echo "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), $(uname -m)"
mkdir -p "$work/mount" "$pictures"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/mount" "$image"
ditto "$work/mount/AgentUsage.app" "$work/AgentUsage.app"
hdiutil detach -quiet "$work/mount"
programs=$work/AgentUsage.app/Contents/MacOS
version=$(plutil -extract CFBundleShortVersionString raw "$work/AgentUsage.app/Contents/Info.plist")

for tool in usaged usage-cli; do
    says=$(within 30 "$programs/$tool" --version) || fail "$tool doesn't run (exit $?)"
    [[ "$says" == *"$version"* ]] || fail "$tool --version says '$says', not $version"
    echo "ok: $tool runs ($says)"
done

python3 scripts/demo-digest.py "$work/demo.json"
within 120 "$programs/AgentUsage" --demo-digest "$work/demo.json" --snapshot "$pictures" -activityPeriod 7D ||
    fail "the app doesn't run, found a fault (named above), or didn't finish in two minutes (exit $?)"

# A picture that is there can still be empty: one colour, or a bare ground
# with nothing on it. The panel is drawn at two pixels a point: 360pt wide,
# and a scroll bar wider on a small screen where bars always show (CI's).
for name in panel-dark panel-light; do
    picture=$pictures/$name.png
    [ -s "$picture" ] || fail "the app ran and drew no $name.png"
    sips -s format bmp "$picture" --out "$work/$name.bmp" >/dev/null
    python3 - "$work/$name.bmp" "$name" <<'PY' || fail "$name.png is not a picture of the panel"
import struct
import sys

data = open(sys.argv[1], "rb").read()
start = struct.unpack_from("<I", data, 10)[0]
width, height = (abs(side) for side in struct.unpack_from("<ii", data, 18))
size = struct.unpack_from("<H", data, 28)[0] // 8
stride = (width * size + 3) // 4 * 4
rows = [data[start + row * stride:][:width * size] for row in range(height)]
colours = {row[at:at + size] for row in rows for at in range(0, len(row), size)}
drawn = sum(row != row[:size] * width for row in rows)
print(f"{sys.argv[2]}: {width}x{height}, {len(colours)} colours, {drawn * 100 // height}% of its rows drawn on")
sys.exit(not (720 <= width <= 800 and height >= 1000 and len(colours) >= 200 and drawn * 4 >= height))
PY
done
echo "test-app-runs: the app and both tools run here; $(find "$pictures" -name '*.png' | wc -l | tr -d ' ') pictures drawn"
