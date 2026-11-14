# GitFuse — project guide for Claude

## What we're building

A native macOS Git client designed for **large monorepos with many (sometimes nested) git submodules**.
It is built for the owner's personal daily use first; monetization and public release come later.

### The owner's real workflow (design everything around this)

1. Work in the main (parent) repo. Changes across the parent and all submodules appear together, flat.
2. Commit inside each changed submodule. This changes the submodule pointer (hash) in the parent.
3. Commit the parent to record the new pointers (plus any parent file changes).
4. Push in the correct order: submodules first (deepest first), parent last.

### Mistakes the app must prevent

- Committing inside a submodule on a **detached HEAD** (commit can be orphaned).
- Pushing the parent **before** the submodule (teammates get a pointer they can't fetch).
- Committing some submodules but **forgetting** others the parent code depends on.
- Accidentally moving a submodule pointer **backwards** (e.g. stale checkout + `commit -a`).
- Branch mismatch between parent and submodules going unnoticed.

### Product principles

1. **One logical change across many repos = one flow.** Users think in features, not repos.
2. **Full transparency: Plan → Run → Log.** Every significant action shows the exact git commands
   before it runs (a "plan card"). Every executed command is kept in a visible command log with output.
3. **Simple, slightly playful interactions** (drag-and-drop, two-click alternatives) that never hide what happens.
4. **Safety by default:** pre-flight checks, explicit confirmation for history/remote-changing actions,
   undo snapshots for risky operations.
5. **Native macOS feel:** SF Pro for UI, SF Mono for commands, standard toolbar/sidebar, keyboard-friendly,
   light and dark mode. Semantic colors (green = in sync, amber = attention, red = blocked, gray = untouched),
   always paired with an icon or label, never color alone.

### Scope decisions

- GitFuse works on **local folders**: the owner opens a project folder (picker, drag-and-drop, recents).
- **GitHub only through the owner's `gh` CLI, read-only**: the Pull Requests view runs `gh pr list` / `gh pr view`
  (class `network`, via `GitRunner.runNetworkTool`, shown in the Command log) for github.com remotes. GitFuse itself
  has no GitHub account, token, API client or OAuth flow: Sign In / Sign Out / Install run `gh auth login`,
  `gh auth logout`, `brew install gh` in the built-in Terminal and `gh` keeps the login. Nothing GitFuse runs through
  `gh` may write to GitHub (no creating, merging or commenting on PRs, no branch-rule checks) without asking first.
  Checking a PR out is plain git from a plan. Git remotes are still reached only through the git binary, using the
  owner's existing SSH/credential setup. Design board 9c (GitHub connection) stays out of scope.
- A plain `git clone <url>` may be offered (a Phase 1 question) because it is just git.

## Tech stack (decided in Phase 0)

- Swift 6 language mode with complete strict concurrency; SwiftUI, dropping to AppKit where SwiftUI is weak
  (large diff text views, complex drag-and-drop).
- Minimum macOS **15 Sequoia**. Built with the latest Xcode SDK, so standard toolbars and sidebars get the
  system's current look (Liquid Glass). That is accepted; don't fight it to match the flat mockups.
- `GitFuse.xcodeproj` is hand-maintained and uses Xcode **file-system synchronized folders**: files added under
  `GitFuse/` are picked up automatically. **Do not add per-file entries to `project.pbxproj`.**
- Bundle ID `com.aswinranjith.GitFuse`.
- Local Swift package `Packages/GitFuseCore` holds all git logic with **no SwiftUI/AppKit imports**
  (a test enforces this), so it can be unit-tested headlessly. Tests use Swift Testing.
- Distribution: Developer ID, outside the Mac App Store (Phase 10). Until then the app is signed locally
  ("Sign to Run Locally", no team). **App Sandbox OFF** (the sandbox breaks access to `~/.ssh`, git config,
  and calling the git binary). **Hardened Runtime ON** (needed for notarization later).
- No third-party dependencies (runtime or build tooling) without asking first. Approved so far: **SwiftTerm**
  (MIT, pinned to exactly 1.11.2: newer releases need the Metal Toolchain or a build plugin) for the built-in terminal
  only; it lives in the app target, never in GitFuseCore.

## Build & test commands

- Core tests: `swift test --package-path Packages/GitFuseCore`
- App build: `xcodebuild -project GitFuse.xcodeproj -scheme GitFuse -configuration Debug -derivedDataPath build build`
- All tests through the Xcode scheme: `xcodebuild -project GitFuse.xcodeproj -scheme GitFuse -derivedDataPath build test`
- Release DMG for another Mac: `Scripts/make-release-dmg.sh [existing .xcarchive] [output.dmg]` (archives into Xcode's
  Organizer, exports the app, writes `~/Desktop/GitFuse-<version>.dmg`; ad-hoc signed until Phase 10).
- Fixtures: `Scripts/make-fixtures.sh [dir]` (default `$TMPDIR/gitfuse-fixtures`); the working repo is
  `<dir>/work/android-app`. Speed tests at the owner's scale: `Scripts/make-many-submodules.sh [dir] [count=78]`
  (`<dir>/work/app`, packages on `release/12_nov` named in `.gitmodules`). Owner's manual-test playground:
  `Scripts/make-playground.sh [dir]` (default `~/GitFuse-Playground`, re-run to reset; `<dir>/work/super-app` with 34
  submodules, one scenario per package, teammate clones in `<dir>/teammate/`; what to try is in `<dir>/PLAYGROUND.md`).
- Looking at the UI without screen-recording permission (Debug builds, `GitFuse/App/DebugHarness.swift`):
  `open -n --env CFFIXED_USER_HOME=<scratch>/home --env GITFUSE_SNAPSHOT_DIR=<scratch>/shots
  [--env GITFUSE_DEBUG_OPEN=<path>[:+<path>]] [--env GITFUSE_DEBUG_SHOW_SWITCHER=<project>]
  [--env GITFUSE_DEBUG_SELECT=<project>:<repo path>] [--env GITFUSE_DEBUG_HIDE_LOG=1] [--env GITFUSE_DEBUG_TERMINAL=<command>]
  [--env GITFUSE_DEBUG_SELECT_CHANGE=<project>:<repo>:<file or pointer/<path>> [--env GITFUSE_DEBUG_STAGE_SELECTED=1]]
  [--env GITFUSE_DEBUG_SHOW_DISCARD=<project>[:<filter>]] [--env GITFUSE_DEBUG_COMMIT=<project>:<message> [--env GITFUSE_DEBUG_COMMIT_RUN=<branch>]]
  [--env GITFUSE_DEBUG_SYNC=<project>:pull|push|sync|update|setup[:run] (push:review opens the push review; GITFUSE_DEBUG_PUSH_SUBMODULE=1 selects its first submodule)] [--env GITFUSE_DEBUG_MODE=changes|history|branches|sequences|stashes|pullRequests (with a stand-in `gh` first on `--env PATH=`)] [--env GITFUSE_DEBUG_SHELVE=<project>:<name>[:run|:unshelve]]
  [--env GITFUSE_DEBUG_HISTORY_SELECT=<n> [--env GITFUSE_DEBUG_HISTORY_POINTER=1 (opens its first moved submodule)]] [--env GITFUSE_DEBUG_BRANCH_MERGE=<branch>] [--env GITFUSE_DEBUG_BRANCH_POPOVER=<project>] [--env GITFUSE_DEBUG_PREFILL=<project>]
  [--env GITFUSE_DEBUG_REF_SHEET=<project>:<repo>:reset|checkout|tag|edit|rename|compare|worktree|newbranch|revert|undo|rebase|squash|drop|switch[:<revision>][:continue|:run]]
  [--env GITFUSE_DEBUG_MENU_BAR=1 (hosts the menu bar popover in a window)] [--env GITFUSE_DEBUG_WHATS_NEW=<project>] [--env GITFUSE_DEBUG_FAILURE_HELP=1 (opens the first "Why did this fail?" popover)] [--env GITFUSE_DEBUG_QUICK_RUN=<project>] [--env GITFUSE_DEBUG_UNDO=<project>] [--env GITFUSE_DEBUG_SETTINGS=1] [--env GITFUSE_DEBUG_PROJECT_SETTINGS=<project>] [--env GITFUSE_DEBUG_SEQUENCE=<project>:<sequence>[:<var>=<value>][:run]]
  build/Build/Products/Debug/GitFuse.app --args -ApplePersistenceIgnoreState YES [-didCompleteFirstLaunch NO]`.
  The app writes PNGs of each window every 1.5 s: `<window>.png`, `<window>-layers.png`, `<window>-sidebar.png` (the
  split view's sidebar is a glass panel, so its hosting views are composited separately) and `<window>-composite.png`
  (hosting + scroll document views composited: on macOS 27 SwiftUI scroll-view contents don't draw in `<window>.png`;
  the composite is drawn at half size in the lower-left). Colors and vibrancy in the composites aren't reliable. `CFFIXED_USER_HOME` isolates Application Support but **not preferences** (they go
  through cfprefsd and are shared with the owner's copy), so override preferences with `--args -key value` (read-only)
  instead of changing them. **Always pass `-ApplePersistenceIgnoreState YES`**: otherwise macOS restores the owner's
  project tabs into the test copy (and it reads those real repos). Never launch the binary directly without the
  `--env` isolation. Quit the test copy with `NSRunningApplication.terminate` for its pid (not `kill`); a copy with a sheet
  open ignores that, so fall back to `forceTerminate` after a few seconds (test copies only). Liquid Glass
  (toolbar items, popover and alert backgrounds) doesn't render in these snapshots.
- Status timings on any repo (read-only): `GITFUSE_BENCH_REPO=<path> swift test --package-path Packages/GitFuseCore
  --filter StatusPerformance` (`GITFUSE_BENCH_GIT` picks another git).

## Architecture rules (non-negotiable)

1. **All git goes through `GitRunner`.** It shells out to the system git binary via `Process`.
   No libgit2, no reimplementing git logic. This makes the displayed commands literally true.
2. **Every invocation produces a `CommandRecord`**: argv, working directory, start time, duration, exit code,
   stdout/stderr, and the user action it belongs to. Commands are displayed as copy-pasteable shell lines
   (proper quoting) and must be exactly what ran. Background refreshes (status after FSEvents/focus) are
   recorded too, but grouped under a "Background" action that the Command log hides by default. Background
   records have their own memory budget (last 2,000) and only failed ones are written to disk.
3. **Four command classes** (`CommandClassifier`; anything it doesn't recognise counts as `historyOrRemote`):
   - `readOnly` (status, log, diff, rev-parse…): run freely; use `GIT_OPTIONAL_LOCKS=0` so background
     refreshes don't fight the user's terminal for `index.lock`.
   - `indexOnly` (stage/unstage): run immediately on user action, but always logged.
   - `network` (fetch without a local-ref refspec, ls-remote): contacts a remote but never changes branches, the index
     or working files. Runs only on explicit user action or the auto-fetch schedule the owner turned on; always logged.
   - `historyOrRemote` (commit, merge, rebase, cherry-pick, reset, push, pull, clone, submodule update, branch create/delete,
     config writes, discarding changes…): **only run from an approved Plan.**
4. **Never parse human-readable output.** Use machine formats: `status --porcelain=v2 --branch -z`,
   `--format=` with `%x00` separators, `ls-files --stage -z`, `for-each-ref --format=`, etc.
5. **Environment:** always set `GIT_TERMINAL_PROMPT=0` (never hang waiting for credentials).
   A Finder-launched app does not inherit the user's shell PATH: resolve the git path and login-shell
   environment at startup so hooks, git-lfs, and Homebrew tools keep working. Default git = the one on the
   login shell's PATH (on the owner's Mac today: `/usr/bin/git`, Apple Git 2.54; Homebrew git 2.56 also exists
   at `/opt/homebrew/bin/git`), overridable in Settings.
6. **Submodules:** operate on each repo with `git -C <path>`. The app computes recursion itself from its
   repo tree: commits deepest-first, pushes children-before-parent.
7. **Never block the main thread.** Long operations are async and cancellable. Status refresh is driven by
   FSEvents with debouncing; status across repos runs in parallel with a concurrency limit.
8. **Destructive commands** (`reset --hard`, `clean -fd`, `push --force`, `branch -D`, checkout over a dirty tree)
   need an extra explicit confirmation and an undo snapshot where possible. This includes destructive steps
   inside an Undo plan.

## Native macOS mapping of the design

- Main window: `NavigationSplitView` (repo sidebar | changes list | diff); the commit panel
  ("What did you change?") is a collapsible `.inspector`, so the window still fits a 13" screen.
- Fonts: SF Pro / SF Mono (the mockups use Inter; ignore that).
- Multiple projects open as native window tabs, with a project switcher in the toolbar (board 9b).
- Undo snapshot refs live under `refs/gitfuse/snapshots/`. App data lives under
  `~/Library/Application Support/GitFuse/`. GitFuse never writes its settings into the user's repo.

## Development safety

- **Never run `indexOnly` or `historyOrRemote` git commands on the owner's real repositories during development.**
  Use fixture repos generated by `Scripts/make-fixtures.sh` into a temp directory.
- Read-only commands on a real repo (e.g. for performance testing) only with the owner's explicit permission and path.
- Local-path submodules in fixtures require `protocol.file.allow=always` on modern git. The fixture script sets it
  through `GIT_CONFIG_*` env vars while building, and in each fixture repo's local config afterwards.
- The fixture script ignores the owner's global/system git config (`GIT_CONFIG_GLOBAL=/dev/null`) and uses fixed
  commit dates, so submodule commit hashes are deterministic.
- Fixture shape (mirrors the design sample data):
  - `android-app` (branch `feature/login`, 1 modified file) with a bare remote
  - `libs/core` (branch `feature/login`, 2 modified files, 1 unpushed commit "Add token refresh" not yet recorded in the parent)
  - `libs/network` (detached HEAD, 1 modified file)
  - `libs/design-system` (branch `main`, clean) with nested `libs/design-system/icons` (branch `main`, 3 new files)
  - Each repo has its own bare "remote" so fetch/pull/push can be tested.
  - `<dir>/work/android-app-uninit`: a plain clone of the same remote whose 3 submodules were never initialized.
  - `<dir>/work/pointer-lab` (remotes in `<dir>/remotes/lab/`): parent on `main`, 1 ahead and 1 behind origin, with one
    submodule per remaining pointer state: `libs/unpushed`, `libs/backwards`, `libs/behind` (checkoutBehind),
    `libs/diverged`, `libs/missing` (unknown: recorded commit not fetched), `libs/unfetched` (unknown: no remote refs).

## Domain glossary

- **Superproject / parent:** the repo containing submodules.
- **Recorded pointer:** the commit the parent records for a submodule (gitlink, mode 160000).
- **Pointer health states:** `inSync`, `submoduleAhead` ("not recorded": submodule HEAD has commits not recorded in
  parent), `checkoutBehind` (checkout is older than the recorded commit, e.g. after pulling the parent without
  updating submodules; committing the parent with `-a` would move the pointer backwards), `diverged` (each has commits
  the other doesn't), `pointerUnpushed` (parent records a commit not on the submodule's remote-tracking refs),
  `pointerBackwards` (recorded commit is an ancestor of what the parent's upstream records), `unknown` (not enough
  fetched data to decide). A row shows the most serious one. **Detached** and **uninitialized** are HEAD states,
  shown next to pointer health (a detached submodule can match its pointer exactly).
- **Plan:** an ordered list of steps; each step = repo + argv list + plain-English explanation + risk level.
- **Cascade commit:** commit selected submodules deepest-first, then commit the parent with updated pointers.
- **Update Submodules** (was "Sync"; = `git submodule update`, done carefully): put each submodule at the commit its parent
  records, on its branch where possible. **Update Submodules to Latest Remote** (= `submodule update --remote`): move each
  to the newest commit of the branch it follows (`.gitmodules` `branch`) and stage that in the parent. **Initialize
  Submodules** (was "Set Up"; = `submodule update --init`). The UI says "the commit its parent uses" or "new commits"
  (as `git status` does), not "pointer". Branch actions use Android Studio's words: Checkout, Checkout and Rebase,
  Checkout Tag or Revision.
- **Sequence:** a saved, named list of steps (git commands, GitFuse actions, pauses) the owner can re-run;
  it runs through the same Plan engine.

## Working agreement (how Claude should work in this repo)

- **Start of every phase:** read this file and `docs/PROGRESS.md`; ask the phase's questions plus any others
  that matter; list design/technical concerns; propose a plan (files, types, tests) and **wait for approval**
  before writing code.
- **Ask instead of guessing** on UX decisions, anything touching user data or remotes, new dependencies,
  and minimum versions. Offer 2–3 options with a recommendation when asking.
- Stay inside the current phase's scope. If something belongs to a later phase, note it in PROGRESS.md instead.
- Small commits per logical step with clear messages.
- **End of every phase:** tests pass; give the owner a manual test checklist; update `docs/PROGRESS.md`
  (what was built, decisions made, known issues, next steps); commit.

## Design reference

Mockups live in `docs/design/`. `docs/design/README.md` lists every board, its rendered PNG in
`docs/design/screens/`, and the phase that uses it. Match their layout and states, but flag anything that conflicts
with native macOS conventions or these rules.
