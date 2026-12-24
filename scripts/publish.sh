#!/bin/zsh
# Publishes the current version as a GitHub release: the tag's own annotation
# as the notes. Creating it starts .github/workflows/release.yml, which builds
# the command line package from the tag, attaches it and updates the Homebrew
# tap (2026-12-24). The APP is still not published (2026-09-20): one strangers
# can open needs a Developer ID and notarization, so it is built and signed by
# the Mac that runs it (README → Install). The release is also the feed the
# app's update check reads — what makes "a new version is tagged, pull and
# rebuild" appear.
#
# Run AFTER the release commit and its annotated tag exist and are pushed.
# `mise run dist` still builds a signed zip for carrying to another Mac of
# your own; nothing here uploads it, and nothing should.
set -euo pipefail

ROOT="${0:A:h:h}"
VERSION=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' \
    "$ROOT/Sources/UsageCore/AppIdentity.swift")
TAG="v$VERSION"

if ! git -C "$ROOT" rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "Tag $TAG does not exist — tag the release commit first." >&2
    exit 1
fi

cd "$ROOT"
# The app asks this repository, by name, for its updates, and the formula
# downloads from it: a release under any other name would strand both.
REPOSITORY=$(sed -n 's/.*static let repository = "\(.*\)".*/\1/p' \
    "$ROOT/Sources/UsageCore/AppIdentity.swift")
ACTUAL=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
if [[ "$ACTUAL" != "$REPOSITORY" ]]; then
    echo "AppIdentity names $REPOSITORY, but the repository is $ACTUAL — rename it on GitHub first." >&2
    exit 1
fi

if gh release view "$TAG" >/dev/null 2>&1; then
    echo "Release $TAG already exists — nothing to publish."
    exit 0
fi

# subject + body, NOT %(contents): tags are GPG-signed, and %(contents) carries
# the signature block — every release through v0.100.1 ended in one.
NOTES=$(git tag -l --format='%(contents:subject)%0a%0a%(contents:body)' "$TAG")
gh release create "$TAG" --verify-tag --title "$TAG" --notes "$NOTES"

echo "Published $TAG — the command line package follows: gh run watch, or the Actions page"
