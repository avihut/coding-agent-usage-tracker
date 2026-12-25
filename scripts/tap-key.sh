#!/usr/bin/env bash
# Gives the release workflow its key to the Homebrew tap: a deploy key, which
# can write to that one repository and to nothing else, and doesn't expire.
# Made here, handed to GitHub, deleted here. It is never printed, so run it
# again rather than look for it: a new key replaces the old one.
#
# Run it yourself. It adds a key to one of your repositories and a secret to
# the other, with your own `gh` sign-in.
set -euo pipefail

repo=avihut/agent-usage
tap=avihut/homebrew-tap
secret=HOMEBREW_TAP_KEY
title="agent-usage release"

fail() {
    echo "tap-key: $1" >&2
    exit 1
}

command -v gh >/dev/null || fail "needs the GitHub CLI: brew install gh"
[ "$(gh api "repos/$tap" --jq .permissions.admin)" = true ] ||
    fail "the account gh is signed in with can't add keys to $tap"

keys() { gh api --paginate "repos/$tap/keys" --jq ".[] | select(.title == \"$title\") | .id"; }
before=$(keys)

umask 077
work=$(mktemp -d)
stored=false
# A key whose other half GitHub never got is of no use to anyone: take it back.
cleanup() {
    rm -rf "$work"
    [ "$stored" = false ] || return 0
    for id in $(keys); do
        grep -qx "$id" <<<"$before" || gh api --method DELETE "repos/$tap/keys/$id" --silent
    done
}
trap cleanup EXIT

ssh-keygen -q -t ed25519 -N "" -C "$title" -f "$work/key"
gh api --method POST "repos/$tap/keys" --silent \
    -f title="$title" -f key="$(cat "$work/key.pub")" -F read_only=false
gh secret set "$secret" --repo "$repo" <"$work/key"
stored=true

for id in $before; do
    gh api --method DELETE "repos/$tap/keys/$id" --silent
done
echo "tap-key: done. Releases can now update $tap, and nothing else."
