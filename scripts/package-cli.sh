#!/usr/bin/env bash
# Builds the command line package: agent-usage, the dashboard and the engine,
# universal, in one archive — and the Homebrew formula that installs it.
#
#   scripts/package-cli.sh      → dist/agent-usage-<version>-macos.tar.gz
#                                 dist/agent-usage.rb
#
# Publishes nothing: .github/workflows/release.yml attaches the archive to a
# GitHub release and copies the formula to the tap. Ad-hoc signed on purpose:
# Homebrew sets no quarantine on what a formula installs, so Gatekeeper never
# asks who signed it, and the token is read through Apple's own `security`,
# which doesn't depend on our signature (docs/WORKFLOW.md, Distribution).
#
# NEVER a .zip: every installed app's updater offers a release's zip as its
# own next version (GitHubRelease.updateAsset).
set -euo pipefail
cd "$(dirname "$0")/.."

identity=Sources/UsageCore/AppIdentity.swift
version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$identity")
repository=$(sed -n 's/.*static let repository = "\(.*\)".*/\1/p' "$identity")
[ -n "$version" ] && [ -n "$repository" ] || {
    echo "package-cli: cannot read the version or the repository from $identity" >&2
    exit 1
}

stage=dist/package/agent-usage-$version
archive=agent-usage-$version-macos.tar.gz
rm -rf dist/package "dist/$archive" dist/agent-usage.rb
mkdir -p "$stage"

for product in usage-cli usaged; do
    swift build -c release --arch arm64 --arch x86_64 --product "$product"
done
products=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
cp "$products/usage-cli" "$stage/agent-usage"
cp "$products/usaged" "$stage/usaged"

# No MACOSX_DEPLOYMENT_TARGET: cargo hands it to its own proc-macro libraries
# too, and dyld refuses those once stripped at 15.0 ("mis-aligned LINKEDIT").
# The formula is what requires macOS 15.
slices=()
for target in aarch64-apple-darwin x86_64-apple-darwin; do
    rustup target add "$target"
    cargo build --release --locked --manifest-path tui/Cargo.toml --target "$target"
    slices+=("tui/target/$target/release/usage-tui")
done
lipo -create "${slices[@]}" -output "$stage/usage-tui"

for tool in agent-usage usaged usage-tui; do
    strip -x "$stage/$tool"
    codesign --force --sign - --identifier "io.github.avihut.$tool" "$stage/$tool"
    codesign --verify --strict "$stage/$tool"
    [ "$(lipo -archs "$stage/$tool" | tr ' ' '\n' | sort | tr '\n' ' ')" = "arm64 x86_64 " ] || {
        echo "package-cli: $tool is not universal" >&2
        exit 1
    }
    # Both halves, where this Mac can run Intel code.
    for arch in arm64 x86_64; do
        arch "-$arch" /usr/bin/true 2>/dev/null || {
            echo "note: this Mac can't run $arch — $tool's $arch half is unproven"
            continue
        }
        said=$(arch "-$arch" "$stage/$tool" --version)
        [ "$said" = "$tool $version" ] || {
            echo "package-cli: $tool ($arch) says '$said', AppIdentity says $version" >&2
            exit 1
        }
    done
done
cp LICENSE "$stage/"

COPYFILE_DISABLE=1 tar --no-xattrs -czf "dist/$archive" -C dist/package "agent-usage-$version"
sha256=$(shasum -a 256 "dist/$archive" | cut -d' ' -f1)
sed -e "s|@REPOSITORY@|$repository|" -e "s|@VERSION@|$version|" -e "s|@SHA256@|$sha256|" \
    -e "s|@URL@|https://github.com/$repository/releases/download/v$version/$archive|" \
    packaging/agent-usage.rb >dist/agent-usage.rb

echo "Wrote dist/$archive ($(du -h "dist/$archive" | cut -f1 | tr -d ' ')) and dist/agent-usage.rb"
