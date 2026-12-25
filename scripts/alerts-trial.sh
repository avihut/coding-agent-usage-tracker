#!/usr/bin/env bash
# Builds "Agent Usage Alerts Trial.app" into .build/alerts-trial/ and stops
# there: starting it is a person's step, because it shows macOS's permission
# prompt. A trial copy of the real app would not be safe — it claims the
# launch agent and opens the live settings — so this one shares only the
# alert code, under its own bundle id.
#
# After the trial: quit it, delete the app, its folder
# (~/Library/Application Support/io.github.avihut.AlertsTrial) and its
# settings (`defaults delete io.github.avihut.AlertsTrial`).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
source_file="$root/scripts/alerts-trial.swift"

# What the live install hangs off. The trial may not name any of it.
if grep -nE 'AppDefaults|LaunchAgentInstaller|ProviderRegistry|StorageScope|IdentityMigration|AppUpdater|AppIdentity|MeteringHost' "$source_file"; then
    echo "The trial program names a part of the live install (above); it must not." >&2
    exit 1
fi

work="$root/.build/alerts-trial"
package="$work/package"
rm -rf "$package/Sources"
mkdir -p "$package/Sources/AlertsTrial"
ln -s "$root/Sources/UsageCore" "$package/Sources/UsageCore"
ln -s "$source_file" "$package/Sources/AlertsTrial/AlertsTrial.swift"
ln -s "$root/Sources/AgentUsage/Alerts/AlertSender.swift" "$package/Sources/AlertsTrial/"
ln -s "$root/Sources/AgentUsage/Alerts/AlertsCard.swift" "$package/Sources/AlertsTrial/"
ln -s "$root/Sources/AgentUsage/Settings/SettingsScaffolding.swift" "$package/Sources/AlertsTrial/"
cat >"$package/Package.swift" <<'PACKAGE'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "alerts-trial",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "UsageCore"),
        .executableTarget(name: "AlertsTrial", dependencies: ["UsageCore"]),
    ]
)
PACKAGE
swift build --package-path "$package"

app="$work/Agent Usage Alerts Trial.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build --package-path "$package" --show-bin-path)/AlertsTrial" "$app/Contents/MacOS/AlertsTrial"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>AlertsTrial</string>
	<key>CFBundleIdentifier</key>
	<string>io.github.avihut.AlertsTrial</string>
	<key>CFBundleName</key>
	<string>Agent Usage Alerts Trial</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
</dict>
</plist>
PLIST
"$root/scripts/sign.sh" "$app"
echo "Built, not started: $app"
