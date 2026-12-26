# Security policy

This app reads a local OAuth access token and local agent transcripts, so
reports about how it handles them are taken seriously.

## Reporting a vulnerability

Report privately through GitHub: **Security → Report a vulnerability** on this
repository (private vulnerability reporting is enabled). Please don't open a
public issue for anything exploitable. This is a one-maintainer project;
expect an acknowledgement within a week.

## What counts

The app's hard rules are written down in `docs/SPEC.md` §10 and summarized in
`docs/PRIVACY.md` ("Credential rules"). A way to make the app break one of them is a
vulnerability — for example:

- the access token (or any credential) being logged, persisted, placed in a
  URL or an error message, or sent anywhere but the vendor's own API;
- the refresh token being read, or the Keychain being written;
- a request to any host outside the documented destinations, or account data
  attached to one of the anonymous ones (pricing, status, release feed);
- Claude Code's name on any request but the one for saved resets; that one going
  out for a sign-in that was turned off, or before a person was shown the notice
  about it; any request that uses a reset;
- a write inside an agent's home other than the one documented retention
  setting;
- the update path installing something the person didn't click, or a bundle
  that wasn't verified;
- the control socket or the on-disk digest being usable by another user.

## Supported versions

Only the newest tagged version: the fix is a new release, which reaches the
command line package through `brew upgrade`, and the app through its own
update button, `brew upgrade` or a rebuild, whichever installed it.

## What this project publishes

Two things. The command line package, `agent-usage-<version>-macos.tar.gz` on
this repository's releases, installed by `brew install avihut/tap/agent-usage`
(README → Install). GitHub Actions builds it from the released tag and attests
to it, so you can check that an archive came from here:

```sh
gh attestation verify agent-usage-<version>-macos.tar.gz --repo avihut/agent-usage
```

And, from the first release that carries it, the menu bar app:
`AgentUsage-<version>.dmg` on the same releases, which is also what
`brew install --cask avihut/tap/agent-usage-app` downloads. The maintainer
signs it with an Apple Developer ID and Apple notarizes it. The signing key is
on no server: not in GitHub Actions, and not reachable from a pull request.
macOS checks both when you open it, and so can you:

```sh
spctl --assess --type execute --verbose /Applications/AgentUsage.app   # source=Notarized Developer ID
```

An "AgentUsage.app" offered anywhere else is not from this project.
