#!/bin/zsh
# Publishes the current version as a GitHub release: the tag's own annotation
# as the notes, and the menu bar app — built, signed and notarized HERE, by
# package-app.sh, because the signing key lives in this Mac's keychain and
# nowhere else (2026-12-24, maintainer's decision; docs/WORKFLOW.md, Releasing
# the app). Publishing starts .github/workflows/release.yml, which builds the
# command line package from the tag, asks a clean Mac's Gatekeeper about the
# app, and updates the Homebrew tap with both.
#
#   scripts/publish.sh                 after the release commit and its
#                                      annotated tag are pushed
#   scripts/publish.sh --rehearse      build, sign and notarize the app; put
#                                      nothing on GitHub. Needs no tag
#   scripts/publish.sh --without-app   the command line tools alone — for a day
#                                      Apple's notary service is down
#
# The image goes up on a DRAFT, which nobody sees, and the draft is published
# last: every installed copy reads the newest release the moment it exists, so
# it has to be whole by then. A failure before that leaves nothing public, and
# a second run picks the draft up.
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"
MODE="${1:-}"
case "$MODE" in
    ""|--rehearse|--without-app) ;;
    *) echo "usage: publish.sh [--rehearse | --without-app]" >&2; exit 2 ;;
esac

VERSION=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' \
    "$ROOT/Sources/UsageCore/AppIdentity.swift")
TAG="v$VERSION"
IMAGE="dist/AgentUsage-$VERSION.dmg"

if [[ "$MODE" == "--rehearse" ]]; then
    scripts/package-app.sh
    echo "Rehearsed: $ROOT/$IMAGE is signed and notarized, and nothing was published."
    echo "Open it on another Mac, or in another user account: macOS should ask its one ordinary question."
    exit 0
fi

if ! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "Tag $TAG does not exist — tag the release commit first." >&2
    exit 1
fi
# The app is built from this folder, so this folder has to BE the tag.
if [[ "$(git rev-parse HEAD)" != "$(git rev-parse "refs/tags/$TAG^{commit}")" ]]; then
    echo "This worktree is not at $TAG — publish from the release commit." >&2
    exit 1
fi
if [[ -n "$(git status --porcelain)" ]]; then
    echo "This worktree has uncommitted changes — the app would carry them. Commit or remove them first." >&2
    exit 1
fi

# The app asks this repository, by name, for its updates, and the formula and
# the cask download from it: a release under any other name would strand them.
REPOSITORY=$(sed -n 's/.*static let repository = "\(.*\)".*/\1/p' \
    "$ROOT/Sources/UsageCore/AppIdentity.swift")
ACTUAL=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
if [[ "$ACTUAL" != "$REPOSITORY" ]]; then
    echo "AppIdentity names $REPOSITORY, but the repository is $ACTUAL — rename it on GitHub first." >&2
    exit 1
fi

# "true", "false", or nothing when there is no such release.
DRAFT=$(gh release view "$TAG" --json isDraft --jq .isDraft 2>/dev/null) || DRAFT=""
if [[ "$DRAFT" == "false" ]]; then
    echo "Release $TAG already exists — nothing to publish."
    exit 0
fi
if [[ -z "$(git ls-remote --tags origin "refs/tags/$TAG")" ]]; then
    echo "Tag $TAG is not on GitHub yet — git push origin $TAG first." >&2
    exit 1
fi

[[ "$MODE" == "--without-app" ]] || scripts/package-app.sh

if [[ -z "$DRAFT" ]]; then
    # subject + body, NOT %(contents): tags are GPG-signed, and %(contents)
    # carries the signature block — every release through v0.100.1 ended in one.
    NOTES=$(git tag -l --format='%(contents:subject)%0a%0a%(contents:body)' "$TAG")
    gh release create "$TAG" --draft --verify-tag --title "$TAG" --notes "$NOTES"
fi
if [[ "$MODE" == "--without-app" ]]; then
    # An earlier run may have got as far as putting the image on this draft.
    # Read first, then searched: a pipe would take a failed read for "none".
    ASSETS=$(gh release view "$TAG" --json assets --jq '.assets[].name')
    if grep -qxF -- "${IMAGE:t}" <<<"$ASSETS"; then
        gh release delete-asset "$TAG" "${IMAGE:t}" --yes
        echo "Took ${IMAGE:t}, from an earlier run, off the draft."
    fi
else
    gh release upload "$TAG" "$IMAGE" --clobber
fi
gh release edit "$TAG" --draft=false

echo "Published $TAG — the command line package and the Homebrew tap follow: gh run watch, or the Actions page"
