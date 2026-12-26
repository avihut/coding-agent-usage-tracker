# Workflow: gates, hooks, releases, distribution

How work lands: the git hooks and daft's merge gate for the maintainer's
own merges, and CI running the same `mise run gate` for pull requests.

**Read this before** committing, merging, releasing, adding a script, or
changing a lint rule.

Every check is a mise task that both lefthook and daft call — one
definition each. `mise run gate` is the whole set by hand; run it before
showing work.

## Day-to-day tasks

```sh
mise run app    # build + bundle + sign + launch the menu bar app
mise run test   # unit tests
mise run cli    # build + sign usage-cli, run its debug fetch (prints raw JSON)
mise run bundle # assemble + sign the .app without launching it
```

Every lifecycle script in `scripts/` has a matching mise task — `mise tasks`
lists the full catalog, including the AX verification pair
(`axdump` / `axpress`).

## Hooks and the merge gate

- HOOKS AND THE MERGE GATE (2026-09-19): git hooks are lefthook
  (`lefthook.yml`), the merge gate is daft (`daft.yml` `merge:` +
  `pre-merge`/`post-merge`), and EVERY check is a mise task both call — one
  definition each; `mise run gate` is the whole set by hand, run it before
  showing work. CI (`.github/workflows/ci.yml`, since 2026-09-20) runs that
  same `gate` plus `digest-freeze` for pull requests — it exists because a
  merge made with GitHub's button never meets daft's rings; the local gates
  stay the ones the maintainer's own merges pass through. CI RUNS THE GATE
  AS ITS THREE HALVES, one job each, named for what a contributor reads on
  the PR page — `gate-lint` ("Lint, format & repo rules"), `gate-swift`
  ("Swift: strict build + tests"), `gate-tui` ("TUI (Rust): clippy +
  tests") — and `ci-gate` fans them in as the ONE required check (the daft
  repo's pattern), so a job is added, split or renamed without touching the
  ruleset. A new check joins one half, never `gate` directly; guard.sh
  holds both ends: every job is in `ci-gate`'s `needs:`, and every half of
  `gate` is run by a job. The lint and TUI jobs run with
  `--continue-on-error --output keep-order`: one run names every failure,
  because a fork's next run costs the maintainer an approval click. pre-commit
  (staged files, sequential — formatters rewrite what the linter reads
  next): `fmt-swift`, `fmt-rust`, `git diff --cached --check`,
  `lint-swift`, `lint-shell`, `check-config`, `guard`.
  commit-msg: conventional commits via `cog verify` (`cog.toml` adds this
  repo's `release` type; an AREA IS A SCOPE — `feat(menubar): …`, never
  `menubar: …`), a `release:` subject is exactly `release: vX.Y.Z` and must
  equal the staged `AppIdentity.version`, and a commit that moves the
  version must BE that release commit. pre-push: `check`, `tui-clippy`,
  `tui-test`, `test-hooks`, `check-config`, `release-check` (a pushed
  release commit has an ANNOTATED `vX.Y.Z` tag on that very commit —
  publish.sh reads the annotation as the release notes). Push with `daft push`, so the hook runs in the pushed
  branch's own worktree. WARNINGS ARE ERRORS, NEVER GREPPED: an incremental
  `swift build` re-emits nothing for a file it doesn't recompile, so a
  no-op build prints zero warnings whatever the tree holds; `check` is
  `swift test -Xswiftc -warnings-as-errors` (all targets + tests + the
  suite) in its OWN scratch path `.build/strict` — a changed `-Xswiftc`
  flag invalidates the cache, and sharing `.build` would make `check` and
  `mise run app` rebuild the world on each other's heels (~38s cold,
  seconds warm, ~290MB per worktree). Every build/test task also runs
  under `scripts/no-warnings.sh`, which fails a command that exited 0 but
  printed `warning:` — the linker, SwiftPM and cargo warn outside the
  compiler flags' reach — and `check` unsets `UPDATE_GOLDENS`, so a gate
  can never become a golden WRITER. The pattern it caught on day one,
  seven times: an outer Timer/`onChange` closure capturing `self` strongly
  around a `Task { [weak self] … }` — the `[weak self]` belongs on the
  OUTER closure, or a repeating timer keeps its owner alive.
  LINT/FORMAT ARE OPT-IN ALLOWLISTS, because this codebase's layout is
  hand-made on purpose: SwiftLint's defaults are 956 style/size findings
  and SwiftFormat's would rewrite 230 of 249 files. `.swiftlint.yml` =
  twenty correctness rules + `custom_rules`, the home of this file's
  greppable "never again" rules for Swift source (headless core, native
  SecItem calls, key strategies, `chartScrollableAxes`) — add the next one
  THERE; `Tests/.swiftlint.yml` lifts `force_try`/`force_cast`.
  `.swiftformat` = whitespace hygiene only; `modifierOrder`,
  `redundantNilInit` and `todos` were tried and rejected after reading
  their diffs (the last mangled `// MARK: --relative`) — read a rule's
  whole-tree diff before enabling it. `scripts/guard.sh` holds the rules
  that aren't Swift source: token-shaped strings, signing identities,
  package/crate dependencies, the §10 HOST ALLOWLIST (every host `Sources`
  and `tui/src` name — a new host is a §10 amendment first, then a line
  there), script↔mise-task pairing, and every check the merge ruleset
  record requires being a job some workflow defines (a required check
  nothing reports blocks every PR forever). The app scripts are zsh, which
  shellcheck cannot read (SC1071): `lint-shell` gives them `zsh -n` and
  shellcheck the hook scripts, which are bash for that reason (and
  3.2-safe — macOS's own: no apostrophe inside a `${VAR:?message}`, 3.2
  reads it as an unterminated quote — `test-hooks` caught that one).
  THE HOOK SCRIPTS HAVE TESTS: `scripts/test-hooks.sh` (`mise run
  test-hooks`, 157 checks, in pre-push and the merge gate) drives every
  script through its pass AND refusal paths in a throwaway repo under
  `.build/` — a new hook script or rule lands with its cases there. MERGE
  (squash-first since 2026-09-20): `daft.merge.style = squash` — a git
  config, since daft.yml has no key for the STYLE, which is why a personal
  global `squash` once overrode a repo that declared `ff: only` and left a
  squash staged on main that no commit message could land. `ff: only` is
  GONE from daft.yml (a squash can never fast-forward), and the half of it
  worth keeping — the branch already contains the target's tip, so the
  tested tree is the landed tree — is the `source-up-to-date` pre-merge
  ring. Rebase, then `daft merge <branch> --into main -F <message>`: ALWAYS
  pass `-m`/`-F`/`--no-edit`, because a squash opens an editor and an empty
  message is git's own refusal, before any hook, leaving the same staged
  limbo. `source_worktree: clean` stays; rings run in the SOURCE worktree,
  `glob` skips a toolchain the merge never touched, `--skip-tag deep` drops
  the release build (deliberately NOT `mise run bundle`: bundle.sh replaces
  `AgentUsage.app`, possibly the live install's). THE DIGEST FREEZE is
  the one check only a merge can make: the golden is regenerated in place,
  so on any branch code and golden agree and a breaking change +
  `UPDATE_GOLDENS=1` passes both suites — `scripts/digest-baseline.sh`
  exports the TARGET's goldens, and `DigestFreezeTests` + the Rust
  `baseline_goldens_decode` (both inert without `DIGEST_BASELINE_DIR`)
  require that this tree's decoders read them and that every key path they
  carry is still in the current golden (`mise run digest-freeze` by hand).
  The `incoming-commits` ring (`cog check target..HEAD`) catches
  subjects written with `--no-verify`. post-merge (warn-only): the landed
  tree is the gated tree, and unreleased `feat`/`fix` on main prints the
  release ritual. SETUP is `mise run setup` (pinned tools, `cargo fetch
  --locked`, `lefthook install`), cached on its sources; daft's
  post-create, mise's `enter` hook and its `watch_files` all call it.
  Hooks install into the bare repo's SHARED hooks dir, and the launcher
  resolves lefthook as `mise exec -- lefthook` (`lefthook:` in
  lefthook.yml), so hooks run from shells that never activated mise; a
  worktree whose branch has no `lefthook.yml` prints a one-line notice and
  proceeds. mise's `arg()` task templates are deprecated (gone in mise
  2027.5): take arguments through a task's `usage` field, or rely on mise
  appending them to the LAST command of `run`.

## The day the hooks landed: git's discovery variables

- A TEST THAT SPAWNS GIT SCRUBS GIT'S DISCOVERY VARIABLES (2026-09-19, the
  day the hooks landed): git exports `GIT_DIR`/`GIT_WORK_TREE`/
  `GIT_INDEX_FILE` to every hook — always, in this bare-repo-plus-worktrees
  layout — and they OUTRANK `-C`. The pre-push hook runs the suite, so
  `SourceCheckoutProbeTests`' throwaway-repo fixture (`git -C <tmp> init /
  config / commit / tag`) ran against the REAL repository instead: a commit
  "one" by `Test <test@example.com>` on main, a lightweight `v1.2.3` tag,
  and `user.name = Test` written into the shared config (which would have
  re-authored every later commit in every worktree). Nothing reached
  origin. Two layers now: `SourceCheckoutProbe.gitEnvironment()` strips the
  variables for the probe's own reads AND the fixture (unit-tested), and
  the `check` task unsets them before `swift test`. Any new test or script
  that shells out to git does the same — the hook scripts `unset` them at
  the top. Symptom to recognize: a stray commit/tag/config whose author is
  a fixture identity.

## The release ritual

- RELEASE RITUAL — a shipped feature or fix is NOT done until it is
  released, in the same session (a fresh session on 2026-09-03 committed
  two changes and stopped, because nothing had written this down; every
  install stayed behind). THE RELEASE IS A SIDE-EFFECT OF THE MERGE, NOT
  ITS INTENT (user-directed 2026-09-20: "the merge's intent is to bring in
  new code, the side-effect is to issue a release"). So NOTHING ON A BRANCH
  NAMES A VERSION — no bump, no `release:` commit, no tag — and therefore no
  merge ever carries a version move, which is what stops `commit-msg.sh`'s
  "a commit that moves the version must BE the release commit" from applying
  to merges at all. It used to be prepared by hand on the branch; that
  coupled the release to the merge's INPUT, so a squash had to be named
  `release: vX.Y.Z` and the branch's tag stayed behind on a commit that
  never landed.
  RELEASE NOTES COME FROM PR DESCRIPTIONS (user-directed 2026-11-22). Every
  PR used to append its note to `.release-notes/next.md`, so every merge
  conflicted with every other open PR (#37 twice, #40, #42 three times). A
  PR now describes its user-visible change in its DESCRIPTION, under
  `## Release note`: one paragraph per entry, starting `Fixes:` or
  `New:`/`Features:` (repeat the label for another entry, or put bullets —
  `- `, `1. `, tight or loose — under a bare label), or the word `none`.
  In the middle of a paragraph a label counts only as written, capitalised:
  prose wrapped onto "new: …" stays prose. The note ends at the first
  paragraph without a label, so a signature after it stays out. HTML
  comments are not text, except inside a code span. The
  grammar lives in ONE place, `scripts/release-notes.sh` (`mise run
  release-notes`), read both by CI's `release-note` check (`pr-title.yml`,
  re-run on every description edit; Dependabot's bumps exempt) and by
  release.sh, so a description the check passes is one the release can
  read. It is plain bash, `read` and `case` globs: the check runs on
  Ubuntu's mawk and glibc, test-hooks only ever on a Mac. Two bash traps it
  steps around: letter RANGES (bash 3.2 under UTF-8 reads `[A-Z]` in
  collation order, so "n" is in it — letters are spelled out), and
  character-at-a-time trimming (an outsider's 65 000-space line took
  minutes — input is squeezed by `tr` first).
  `next.md` is the MAINTAINER's file — the tag's title (its first line) and
  any prose written by hand — and no PR edits it. Commit it on main before
  the release is cut (no PR touches it); preview with `mise run
  release -- --dry-run`, which writes nothing and so runs anywhere, off main
  and with next.md still uncommitted, and prints the notes.
  On merge, daft's post-merge `release` job (`mise run release`,
  scripts/release.sh) reads the conventional commits since the last tag
  (minor for `feat`, patch for `fix`, nothing otherwise; pre-1.0 a `!` is a
  minor, never an automatic 1.0.0), stamps `AppIdentity.version` — the ONE
  version source, Info.plist is stamped from it — assembles the notes,
  commits `release: vX.Y.Z` with them, resets next.md to its header in the
  same commit, and annotates the tag. THE ASSEMBLY: next.md with every
  merged PR's entries appended under its `Fixes` / `Features` headings — its
  own entries first, then the PRs' in merge order; a heading it lacks is
  added, Fixes then Features; any other heading ("## Upgrading") ends the
  section above it, so entries never land after its text — each entry a
  `- ` bullet wrapped at 76 columns, a first word in plain lower case
  capitalised (never a name: "macOS", "usage-cli"), otherwise verbatim.
  Markdown headings survive into the tag: it is cut with
  `--cleanup=whitespace`, since git's default strip deletes every line
  that starts with `#`. The FIRST LINE is the tag's subject — unless next.md
  starts with a section, and then it has none — and the header's HTML
  comment is stripped (v0.102.0's
  annotation was cut with that comment as its subject and had to be
  re-annotated by hand before the tag was pushed). No title → the subject
  is `vX.Y.Z`; nothing written and nothing collected → the list of
  subjects. To title a release the hook already cut, BEFORE pushing: `git
  tag -d vX.Y.Z && git reset --hard HEAD~1`, commit the title in next.md,
  `mise run release` (a pushed tag never moves).
  WHERE A NOTE IS READ: a subject ending `(#N)` is PR N, and its note is its
  DESCRIPTION AS IT STOOD AT THE MERGE — the text CI's check passed and the
  merger saw. That is the live description (GitHub's GraphQL API through
  `gh`: `body`, `lastEditedAt`, `mergedAt`), unless it was edited AFTER the
  merge: a description stays editable, and a later edit would reach the tag
  unreviewed, so then the copy in the squash commit wins, flagged. That copy
  (the repo's squash-merge message is "pull request body"; read 2026-11-22)
  is NOT simply the merged text: GitHub fixes the message when the merge is
  set up, which for auto-merge is when it is ARMED — #42's squash body is a
  revision two edits older than the description that merged, without its
  note. So it is the fallback, never the source: when GitHub can't be asked
  it stands in, flagged; a squash copy that differs from the description is
  named. A merged note is therefore reworded in the ANNOTATION, before
  pushing: `git tag -f -a vX.Y.Z` opens it in the editor, the tag stays on
  the release commit (release-check holds it). A local `daft merge -F` must
  end its subject in `(#N)`, or the PR is never looked up. Every PR costs
  one `gh` call; when gh fails, a feat/fix with no usable squash copy
  REFUSES the release, anything else (Dependabot's chore bumps) only warns.
  A subject ending in an ISSUE's number falls back to the commit message; a
  commit with no PR contributes a `Release note — Fixes: …` paragraph of its
  own message. A feat/fix PR with no section only warns (every PR before
  2026-11-22 is one: their entries are next.md's own); a malformed note
  REFUSES the release — fix the description (`gh pr edit N`), then `mise run
  release`; post-merge only warns, so the merge stands. A PR that also
  edited next.md is named, since its entry may then ship twice (outside PR
  #22 still carries such an edit — drop it before merging).
  `RELEASE_NOTES_PRS=<json>` stands in for gh, which is how test-hooks
  covers all of it offline, behind a gh stub that fails. THE VERSION BUMP
  READS SUBJECTS ONLY (on main, each is a PR title or the commit itself) —
  bodies are whole descriptions, and a note line "fix: …" is no commit
  type; only `BREAKING CHANGE` is a body's to declare. And through
  here-strings: `printf … | grep -q` under pipefail fails on the SIGPIPE
  grep -q leaves behind once the text outgrows the pipe — v0.103.0..main
  (114 KB, found
  2026-11-22) read as "nothing releasable". It is idempotent:
  a tip that is already `release: vX.Y.Z` only gets its missing tag, which
  is how a branch cut under the OLD ritual still lands correctly.
  IT NEVER PUSHES. Reading the release and then (1) `git push origin main
  vX.Y.Z`; (2) `mise run publish` — the GitHub release from the tag's notes,
  which starts release.yml: the command line package (see Distribution);
  installs of the app see it on their next 6h check and
  say "pull and rebuild" — stay a human step, and `release-check`
  (pre-push) is the backstop if the hook ever leaves a release half made
  (post-merge warns, never rolls back). Tags and commits GPG-sign by config,
  so a locked agent makes the job warn rather than release; `mise run
  release` by hand finishes it — a failed tag through the already-a-
  release-commit path, a failed COMMIT because release.sh puts back the two
  files it staged (before 2026-11-22 they stayed staged, and the rerun
  refused the dirty tree).

## The linked SDK

- macOS draws an app in the look of the SDK its binary RECORDS, not the one
  of the system it runs on: recorded as older than 26, every window, popover
  and control keeps the older look on macOS 26 and later, and nothing warns.
  `vtool -show-build <binary>` prints both numbers: `minos`, the oldest macOS
  it opens on (15.0), and `sdk`.
- SwiftPM's default build system (swiftbuild, Swift 6.4) links through clang
  with `--sysroot`, and clang reads the SDK's version only from `-isysroot`,
  so every build recorded `sdk 15.0`, its deployment target, whatever SDK
  built it (found 2026-10-06, when a new window looked like one from before
  macOS 26). `bundle.sh` and `dist.sh` pass `-Xclang-linker -isysroot <sdk>`
  through `-Xswiftc`; `package-app.sh`'s disk image is built by `dist.sh`.
- `scripts/linked-sdk.sh` (`mise run linked-sdk -- <binary>…`) is the check.
  Both scripts run it on all three programs, `dist.sh` on both processors'
  halves: it refuses a recorded SDK of another major version than the building
  one, and a `minos` that isn't Info.plist's `LSMinimumSystemVersion`.
- THAT IT RUNS ON macOS 15 is CI's to prove: its `oldest-macos` job takes the
  image `package-app` built and runs it there (`mise run test-app-runs --
  <dmg>`): both tools answer, and the app draws its panel from an invented
  digest. The pictures are kept with the run for a week.
- A plain `swift build`, and the command line package (`package-cli.sh`),
  still record 15.0: the first is never launched as an app, the second draws
  no window.

## Signing

Nothing in the repo names a developer account. Every build signs with an
identity resolved on the machine doing the building (`scripts/sign.sh`), in
this order:

1. `CODESIGN_IDENTITY`, if set — pin one per checkout by copying
   `mise.local.toml.example` to `mise.local.toml` (git-ignored) and running
   `mise trust`.
2. The login keychain's first code-signing identity, preferring
   `Apple Development` > `Mac Developer` > `Developer ID Application`.
3. Ad-hoc (`-`), with a warning.

Developer ID comes last since 2026-12-24: it is what a RELEASE is signed with,
and an everyday build carrying it would pass for the released app. Only
`package-app.sh` asks for it, by kind (`CODESIGN_RELEASE=1`), and that path
ignores `CODESIGN_IDENTITY`. A branch cut before then still has the old order:
rebase it, or give it `CODESIGN_IDENTITY="Apple Development"`, before the
certificate exists on that Mac.

```sh
mise run identity   # which identity builds will use, and where it came from
```

A fresh clone with no certificate at all builds and runs ad-hoc: the app,
daemon, and CLI all work, since the Keychain read goes through Apple's
`security` tool rather than our own signature. What ad-hoc costs is
*stability* — every rebuild is a new identity to macOS, so Gatekeeper and
launchd re-evaluate the bundle each time. A real certificate fixes that and
needs no paid membership: sign into Xcode with any Apple ID (Settings →
Accounts), then Manage Certificates → **+** → Apple Development. Those
certificates last a year; when one expires, `mise run identity` falls back to
ad-hoc and signing warns — renew it in the same place, and the identity
survives because its name does.

`mise run dist` — a universal, zipped copy for carrying to another Mac of your
own — refuses ad-hoc outright (`CODESIGN_REQUIRE_IDENTITY`): a build that
leaves the machine that made it must carry a timestamped signature from a real
identity. It is a private convenience, not a release step: its zip is never
published ([Releasing the app](#releasing-the-app) has what is).

- Binaries are signed via `scripts/sign.sh` BEFORE first run with a
  MACHINE-LOCAL identity — NO developer account is named anywhere in the
  repo (2026-09-03; a second contributor's clone failed on the old
  hardcoded certificate). Resolution: `CODESIGN_IDENTITY` (per-checkout via
  git-ignored `mise.local.toml`, example file committed) > keychain
  auto-discovery (Apple Development > Mac Developer > Developer ID
  Application) > ad-hoc with a warning. `mise run identity` shows the
  resolution. Ad-hoc is acceptable for a dev build (the Keychain read
  needs no stable signature since v0.82.1) but `dist.sh` sets
  `CODESIGN_REQUIRE_IDENTITY=1` and refuses it — never ship an ad-hoc
  build. Never reintroduce a hardcoded identity, name, or team ID.

## Distribution and self-update

- THE COMMAND LINE PACKAGE (2026-12-24, maintainer's decision). `brew install
  avihut/tap/agent-usage` installs `agent-usage` (the usage-cli binary;
  `usage-cli` stays as a second name), `usage-tui` and `usaged`, universal.
  WHY IT NEEDS NO DEVELOPER ID: Gatekeeper judges quarantined files, and
  Homebrew quarantines casks, not formulae — so ad-hoc signatures run. The
  same archive downloaded with a browser is quarantined and refused; Homebrew
  is the one supported way in.
  THE STEPS: `mise run publish` creates the release → release.yml checks the
  tag against AppIdentity, runs `mise run package`, attests the archive,
  attaches it, then writes `Formula/agent-usage.rb` to avihut/homebrew-tap
  with the `HOMEBREW_TAP_KEY` secret: a deploy key that can write to that
  repository and nothing else. `mise run tap-key` makes it, stores it and
  never shows it; the maintainer runs it once, and again to replace it. A
  personal token would have to be copied by hand, and would expire. Re-run a failed job
  from the Actions page; every step can run twice. Started by hand the
  workflow builds and publishes nothing.
  NOTHING ON A RELEASE IS EVER A .zip, the app included: through 0.103.0
  `GitHubRelease.updateAsset` fell back to any zip on the release, so every
  standalone app of those versions would take it for its own next version.
  Later ones take `AgentUsage-<version>.dmg` and nothing else
  (`UpdateFeedTests` holds it).
  TESTED ON A CLEAN MAC in CI's `package` job (`mise run test-package`):
  install, engine, upgrade, uninstall, opt-out. That script refuses to run
  anywhere else, because it registers the real launch agent.
  THE DASHBOARD'S VERSION comes from AppIdentity.swift through
  `tui/build.rs`, so nothing has to bump the crate (#11).
- THE APP IS A DISK IMAGE ON THE SAME RELEASE (2026-12-20, user-directed:
  "they both need to be distributable"; supersedes the entry below). One
  file, `AgentUsage-<version>.dmg`, two ways to it: a download, and the cask
  `avihut/tap/agent-usage-app`. The app and the command line tools stay two
  separate installs that share one engine. Each copy has ONE updater: the
  app's button for a download, `brew upgrade` for the cask, git for a checkout.
  THE CASK DECLARES NO `auto_updates` (the app doesn't update that copy), no
  `launchctl:` (Homebrew runs it on upgrades too, and the agent may be the
  tools') and no `quit:` (an Apple event, so macOS would ask permission);
  `packaging/agent-usage-app.rb` says why line by line.
  TESTED ON A CLEAN MAC in CI's `package-app` job (`mise run
  test-app-package`): disk image, install, upgrade, both products together,
  uninstall, the update button, a move, the Trash — all with a certificate the job
  makes for itself. Apple's own word is asked once, by release.yml, of the
  image a release really carries.
- RELEASES CARRIED NO APP from 2026-09-20 to the first disk image
  (maintainer's decision: without a paid Developer ID and notarization,
  "download it, compile it with your own ID, and run it"). An Apple
  Development signature is one Gatekeeper REJECTS on any other Mac (`spctl -a`
  on the v0.100.1 zip: rejected), so the 31 zips published from v0.87.1 to
  v0.100.1 were removed and `mise run publish` now creates the release from
  the tag's annotation alone (`%(contents:subject)` + `%(contents:body)` —
  `%(contents)` carries the GPG signature block, and every earlier release's
  notes ended in one). The release still matters: it is the feed the update
  check reads. `mise run dist` survives as a private tool for carrying a build
  to another Mac of one's own. With no asset on a release nothing offers the
  one-click pipeline below. It checks WHOSE signature a download carries, not
  only that it is intact: `SignerPin` (core) requires the bundle to satisfy
  the running app's own designated requirement — `codesign --verify` alone
  passes an ad-hoc re-sign. An ad-hoc install can therefore vouch for nothing
  and never self-updates, and a changed bundle id or certificate fails the
  same way: by design, the way through is a rebuild. A Developer ID's
  requirement names the team, not the certificate, so a renewed certificate
  passes. `--fake-asset` beside `--fake-update` shows the one-click
  presentation. Info.plist versions are STAMPED from AppIdentity.swift by
  bundle.sh/dist.sh — never hand-edit them (they drifted two releases behind
  when hand-maintained, and the updater verifies downloads by that key).
- DISTRIBUTION CHANNELS (v0.88.0, user-directed "think of it as distribution
  streams"): every install auto-resolves to a channel (`Distribution.channel`,
  UsageCore/Update/DistributionChannel.swift) that owns its whole update story
  — feed URL, whether one-click install may run, and the manual hint when it
  may not. Today's one channel is `GitHubChannel` with three flavors off
  `InstallKind`'s ancestor walk: `.releaseInstall` (standalone bundle, full
  pipeline), `.homebrewCask` (the same, when Homebrew's own record links to
  this bundle: `HomebrewCask`; informs with the `brew upgrade` command) and
  `.sourceCheckout(root:)` (`mise run app` build — polls the SAME feed but
  only informs: pull-and-rebuild hint, never the swap). All the ugly install
  forensics stay inside the channel + `SourceCheckoutProbe` (LOCAL-ONLY `git
  rev-parse` — branch, short sha, is-the-tag-pulled; NEVER networked git,
  which would spend user credentials outside §10's destinations). A future
  store channel returns nil `updateFeedURL` and every update surface goes
  dark. Presentation follows `store.updateCanSelfInstall`;
  `AppUpdater.install` carries the same guard as a belt
  (`Distribution.allowsSelfInstall`), and the drill's `updateFeedURL` override
  forces install-mode through both — the drill's staged bundle sits inside the
  checkout by construction.
- The engine's `UpdateChecker` (UsageCore/Update/) polls
  `api.github.com/repos/avihut/agent-usage/releases/latest`
  every 6h (conditional GET, honest UA — GitHub refuses UA-less requests)
  and publishes `LiveState.appUpdate`. It runs whenever the install's
  channel declares a feed — every GitHub flavor, so the dev worktree now
  shows the card too (as manual guidance). A failed check keeps the last
  card; only a definitive 404 withdraws it. `AppVersion` compares dotted
  ints; unparseable is NEVER newer.
- UI is deliberately a whisper: an accent `arrow.down.circle.fill` beside
  the footer's version label, an "Update to X…" ⋯-menu item, and a
  Settings → General card (install / Check Now / auto-check toggle / skip
  version via `updateSkippedVersion`; a Distribution identity row names
  the channel + checkout coordinates). On a non-installing flavor the
  arrow and menu item open Settings instead, where the card carries the
  pull-and-rebuild hint (sharpened to "just rebuild" when the release tag
  is already local). No menu-bar change, no notifications. A face whose
  own version already equals the card's stays quiet — the daemon lags one
  relaunch behind right after an update.
- One click runs `AppUpdater` (App/AppUpdater.swift): download (host
  allowlist github.com/*.githubusercontent.com), `hdiutil attach` in a private
  folder and `ditto` the app out, `codesign
  --verify --deep --strict`, plist version must MATCH the clicked release,
  stage beside the bundle (same volume), two-rename swap with rollback,
  `launchctl kickstart` the daemon, detached-shell relaunch. Downloads by
  the app carry no quarantine (no LSFileQuarantineEnabled), so Gatekeeper
  doesn't re-interrogate updates.
- Verify UI with `--fake-update <version|current>` (no asset URL — a click
  on the fake opens the releases page, never swaps) plus
  `--fake-channel <release|homebrew|source>` to force ANOTHER flavor's
  presentation on whichever flavor the machine actually is. Drill the real
  pipeline against a localhost feed via the `updateFeedURL` defaults
  override, which forces both the checker and install-mode on in a source
  build. `--install-update` clicks the button by itself, only under that
  override: it is how CI drives the pipeline.

## Releasing the app

The maintainer's steps, on the maintainer's Mac. The signing key and the
notary login are in its login keychain and nowhere else (2026-12-24,
maintainer's decision): GitHub Actions neither signs the app nor could, so no
pull request, action or stolen token can.

Once per Mac:

1. Xcode → Settings → Accounts → Manage Certificates → **+** → Developer ID
   Application (the account holder only). Keep an encrypted export of it: Apple
   issues five at most, and revoking one stops every app signed with it.
2. An app-specific password at account.apple.com, then `mise run notary-login`.
   Changing the Apple Account's password revokes it; run this again then.
3. The `APPLE_TEAM_ID` repository secret: the ten characters under Membership
   details at developer.apple.com/account. Not a key, it can't sign anything;
   a secret so that logs and pull requests don't show it. `gh secret set
   APPLE_TEAM_ID` asks for it.
4. `mise run publish -- --rehearse`: builds, signs, has Apple check it, and
   puts nothing on GitHub. macOS asks once whether `codesign` may use the key.
   Open the image on another Mac, or in another user account.

Every release: `mise run publish`, as before. It refuses unless the worktree is
clean and at the tag, builds and notarizes first, uploads the image to a draft,
and publishes the draft last. `--without-app` publishes the command line tools
alone, for a day Apple's service is down, and takes the image off the draft if
an earlier run put it there. Such a release is announced only to
a checkout build (`DistributionChannel.offers`): a downloaded copy and
Homebrew's can't have it, so they show no arrow, and Settings says it was
released without the app. While it is the newest, a downloaded copy also can't
see an older release that has the app. Then release.yml asks a clean Mac's
Gatekeeper about the image and only then updates the cask; if it refuses, the
cask stays on the version before.

WHOSE APP IT IS is checked twice, because notarized only means Apple knows the
signer: on this Mac against the certificate just used, and in release.yml
against `APPLE_TEAM_ID`. Missing or different, the workflow stops before the
cask; the command line tools' release goes on. This catches a release whose
image was replaced with a stolen GitHub token. It does NOT stop somebody who
can also change the repository's secrets, or the tap itself, and it does not
take the replaced image off the release page. Apps already installed check for
themselves (`SignerPin`).

After the FIRST release with an image, once `brew install --cask
avihut/tap/agent-usage-app` works, the README offers it. Replace its "In the
menu bar" paragraph with this, and delete it here:

> **In the menu bar** — the app, which sets up the same engine:
>
> ```sh
> brew install --cask avihut/tap/agent-usage-app
> ```
>
> Or download the `.dmg` from the
> [latest release](https://github.com/avihut/agent-usage/releases/latest) and
> drag the app to Applications; that copy updates itself with one click. To
> remove either, uninstall it or drag it to the Trash: its engine leaves within
> a few minutes. If you shut the Mac down before that, macOS keeps trying to
> start the engine that is gone. These two lines remove its startup entry:
>
> ```sh
> launchctl bootout gui/$(id -u)/io.github.avihut.usaged
> rm ~/Library/LaunchAgents/io.github.avihut.usaged.plist
> ```
>
> To build it yourself (Xcode and [mise](https://mise.jdx.dev)):


## Carrying a build to another Mac of your own

For a build that isn't a release. The ordinary route is the
[README's install](../README.md#install); `mise run dist` is for a Mac you
would rather not put a toolchain on:

```sh
mise run dist   # universal (arm64 + x86_64), signed with a timestamp, zipped
```

That writes `dist/AgentUsage-<version>.zip` and verifies the signature survives
the round trip. On the target Mac:

```sh
ditto -x -k AgentUsage-<version>.zip /Applications
xattr -dr com.apple.quarantine /Applications/AgentUsage.app
open /Applications/AgentUsage.app
```

The `xattr` step only matters when the transfer set the quarantine bit — AirDrop,
browser downloads, and Messages do; `scp`, `rsync`, and USB sticks don't. Strip
it *before* the first launch: this app is signed with an Apple Development
certificate rather than a notarized Developer ID one, so Gatekeeper rejects it
(`spctl -a` says so here too), and the "Open Anyway" button only appears under
System Settings → Privacy & Security *after* a launch has already been blocked.

The target Mac needs macOS 15+ and Claude Code installed **and signed in**: the
app carries no token, it reads that machine's own login Keychain item, so nothing
of mine travels inside the zip. There is no Keychain dialog to approve — the
item is read through Apple's `security` tool, the same client Claude Code
stores it with. The first launch sets up the background engine (`usaged`) by
itself — that's the whole install.

Keep the bundle in `/Applications`: `SMAppService` registers the launch-at-login
item by path, so moving the app afterwards breaks that toggle.

The signature is timestamped, so it stays valid after the signing certificate
expires. A build carried this way never self-updates — it is told when a
newer version is tagged, and the way to get it is another `mise run dist`.

## The README's media

- THE README IS THE USER'S PAGE (2026-09-20, user-directed "more user
  facing… much more succinct"): what it is, the recordings, install, privacy
  in a paragraph, links. It was 500 lines of amendment history and face
  manuals; those moved to the doc for their area ([PRIVACY.md](PRIVACY.md)
  for every §10 amendment) and new ones land there, not back in the README.
- THE MEDIA NEVER SHOWS REAL USAGE. `mise run media` (`scripts/media.sh`)
  re-makes everything in `docs/media/` against a synthetic digest from
  `scripts/demo-digest.py` (`mise run demo-digest -- out.json` on its own,
  for a demo by hand) — the multi-harness contract golden as the template,
  filled with a seeded, plausible twelve weeks for Claude Code AND Codex
  (user-directed: "Claude Code and Codex at least"), laid out relative to
  now, since a digest whose resets are past renders stale. Codex carries
  ONE meter, the week-long window it actually publishes today. Costs use
  blended rates tuned to what the app's own list-price arithmetic makes of
  the same tallies, so the three faces agree in the pictures.
- THE TERMINAL GIFS come from the `.tape` beside each: a throwaway PATH
  fronts `usage-tui`/`usage-cli` with wrappers that add `--digest`, so a
  tape types what a user would. vhs (0.12) only CAPTURES: its own encode
  fails silently against ffmpeg 8+ (exit 0, no file), so the script
  assembles the GIF from the text and cursor frame layers itself. vhs and
  ffmpeg are brew installs, deliberately not pinned in `mise.toml`. In a
  zsh script, brace a variable that a `:` follows inside an ffmpeg filter —
  `$gap:color` is a history modifier, not a separator.
- THE MENU BAR PICTURES come from the app: `--demo-digest <file>
  --snapshot <dir>` ([UI.md](UI.md#the-demo-hatch)). The script runs the
  bundle's binary directly rather than `mise run hatch`, so the app that is
  already running is never killed; the demo takes no lease and installs no
  launch agent, so it cannot repoint the real one. `media.sh` composes
  `menubar-preview@2x.png` over `panel-<theme>.png` and rounds the panel's
  corners (the popover that rounds them on screen didn't draw it). The bar
  draws with the RECORDING Mac's own menu bar settings — that is where
  "Codex as a ring" comes from — so re-record on a Mac set up the way the
  picture should look.

## The app icon

- THE RENAME (0.102.0, 2026-09-20, maintainer-directed: "the app name should
  be changed to AgentUsage […] any change that needs to be done to support
  it needs to happen"): the app was `ClaudeUsage.app` / `com.avihu
  .ClaudeUsage` / launch agent `com.avihu.usaged` / package and User-Agent
  `claude-usage-menubar`; it is `AgentUsage.app` / `io.github.avihut
  .AgentUsage` / `io.github.avihut.usaged` / `coding-agent-usage-tracker`
  (the repository's name). `AppIdentity` holds all of them — `bundleID`,
  `daemonLabel`, and the two `legacy…` constants that ONLY
  `IdentityMigration` and `LaunchAgentInstaller.retireLegacy` may read; no
  other literal of either id exists in Swift (the TUI has its one Rust
  constant), and AppIdentityTests holds Info.plist to the same value. A
  BUNDLE ID IS A DATA MIGRATION: `IdentityMigration` (core, Storage/) runs
  FIRST in the app and in usaged — before `StorageMigration`, whose lock file
  would create the new root, and before usaged's installer verbs, which read
  the sticky `daemonAutoInstall` out of the very defaults being carried. Its
  order is the design: retire the old agent → wait (bounded) for the old
  engine's lease → MOVE the Application Support and Caches roots
  (`rename(2)`; an entry the new root already holds is never overwritten,
  the old copy stays) → carry defaults keys the new domain lacks (AppKit's
  status-item positions ride along) → marker LAST, so an interrupted run
  retries. The app first asks a running copy of the old bundle id to quit
  (the one AppKit piece). Readers — `usage-cli`, the TUI — never migrate.
  NOT carried, because they belong to a bundle id: the login item
  (`SMAppService` — switch it on again) and whatever a menu bar manager
  remembered about the old status item (the v0.97.2 lesson, this time
  unavoidable). `bundle.sh` deletes a stale `ClaudeUsage.app` beside the new
  bundle: it is still a launchable app under the old id, and one launch of
  it re-creates the old directories. Goldens and captured fixtures keep
  their `ClaudeUsage-<version>.zip` asset names — they are records of real
  releases, not names of this app. `SignerPin` will refuse a one-click
  update ACROSS the rename (the designated requirement names the old
  identifier) — correct, and those copies look for a zip anyway.
- OPEN SOURCE (2026-09-20, after the first outside PR): MIT `LICENSE`,
  `CONTRIBUTING.md`, `SECURITY.md` (private vulnerability reporting),
  Dependabot with a 7-day cooldown. WORKFLOWS are hardened on purpose —
  `pull_request` and NEVER `pull_request_target`, read-only token, every
  action pinned to a commit SHA (a repo setting refuses anything else), no
  event text interpolated into a shell line, fork PRs wait for approval, and
  NO SECRET A PULL REQUEST CAN REACH: CI never signs with a real identity or
  publishes, and the two secrets, the tap's key and the team id, are
  release.yml's. RULESETS
  live as text in `.github/rulesets/` (README there): main's integrity rules
  and the tag immutability rule have NO bypass, the maintainer included — a
  pushed `v*` tag never moves, so re-cut a release BEFORE pushing it; the
  merge requirements are bypassed by the repository admin so `daft merge` + `git push
  origin main vX.Y.Z` keeps working. A PR LANDS by GitHub's squash button
  (the contributor gets a merged PR; a local `daft merge` would leave it
  "closed"), its TITLE is the commit subject (`pr-title.yml`'s `conventional-title`
  check holds it to `cog verify` and refuses `release:`) and its
  DESCRIPTION's `## Release note` its entry in the release notes (the
  `release-note` check), then on main: `git pull`, `mise run release`,
  push, publish. release.sh wants a CLEAN worktree: a title for the
  release is a commit of `.release-notes/next.md` on main first (the
  release ritual above), never a dirty file.
- The app icon (the "cursor fuel" mark — mint prompt chevron, block cursor
  charged yellow→orange to the budget left) has NO checked-in asset:
  `scripts/icon.swift` draws it in CoreGraphics (512-pt design space mapped
  onto Apple's 824-pt grid; ≤32 px renders simplify — heavier chevron, no
  baseline). `scripts/icon.sh` (`mise run icon`) caches the `.icns` at
  `.build/icon/AppIcon.icns`, regenerating only when the renderer changes;
  `bundle.sh`/`dist.sh` copy it into `Contents/Resources` and
  `CFBundleIconFile` points at it. Changing the mark = editing the renderer.
- The agents' logos (`Support/Logos`, [HARNESSES.md](HARNESSES.md#logos)) go
  the same way, into `Contents/Resources/Logos`, before signing. Only the app
  carries them: the command line package holds none.
