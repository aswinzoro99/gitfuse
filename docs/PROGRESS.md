# GitFuse — progress

## Phase 0 — Foundations ✅ (2026-10-31)

### Built
- `GitFuse.xcodeproj`: SwiftUI app target `GitFuse`, shared scheme `GitFuse` (Run = app, Test = GitFuseCore tests).
  Hand-maintained `project.pbxproj` using a file-system synchronized `GitFuse/` folder, so new files need no project edits.
- `Packages/GitFuseCore`: UI-free library + `GitFuseCoreTests` (Swift Testing). Includes a guard test that fails if any
  core source imports SwiftUI/AppKit/UIKit/Cocoa (verified that it catches `@preconcurrency import AppKit`).
- App: one empty 900×600 window showing "GitFuse 0.1.0" (proves the core package is linked).
- `Scripts/make-fixtures.sh`: bare remotes + working clone of `android-app` matching the CLAUDE.md fixture shape.
  Idempotent, deterministic submodule hashes, isolated from the owner's global git config, and it refuses to delete a
  directory it didn't create.
- Docs: `CLAUDE.md` (renamed from Tributary, decisions recorded), `docs/PHASES.md` (re-planned, see below),
  `docs/design/` (original export + PNG render of all 17 boards + README mapping boards to phases).

### Decisions
| Topic | Decision |
|---|---|
| Name | GitFuse (was "Tributary" in the original docs) |
| Bundle ID | `com.aswinranjith.GitFuse` |
| Minimum macOS | 15 Sequoia (dev machine: macOS 26.6, Xcode 27.1, Swift 6.4) |
| Language mode | Swift 6, complete strict concurrency |
| Project file | Hand-written `.xcodeproj` with synchronized folders; no XcodeGen/Tuist |
| Signing | Ad-hoc "Sign to Run Locally" until Phase 10; no Developer ID certificate on this Mac yet |
| Sandbox / runtime | App Sandbox off; Hardened Runtime on |
| GitHub | **No GitHub integration.** Owner opens local project folders; remotes only via git |
| git | Default to the login shell's git: `/usr/bin/git` (Apple Git 2.54). Homebrew git 2.56 also at `/opt/homebrew/bin/git` |
| Command log | Record every command, but background refreshes go in a "Background" group hidden by default |
| Main window | `NavigationSplitView` + commit panel as a collapsible `.inspector`; SF Pro/SF Mono, not the mockups' Inter |
| Multiple projects | Native window tabs + toolbar project switcher (board 9b) |
| Phase plan changes | First launch + projects home + tabs → Phase 1; new Phase 7 = Sequences + ⌘K; menu bar → 8; safety/settings (incl. per-project settings) → 9; release → 10 |

### Fixture output (`git submodule status --recursive` in `work/android-app`)
```
+c16240b74a0525f442d4a8a90bfde3d1228a3ab4 libs/core (heads/feature/login)
 64153a8776b8e8df276cd7bff2c3c044ff34ba2b libs/design-system (heads/main)
 0bec6afd9d67ad73ec8b50ba91f6c09bbdec1e68 libs/design-system/icons (heads/main)
 0ee96c56afe9496609e5820c92537f0a06340c77 libs/network (heads/main)
```
`+` on libs/core = its HEAD (`c16240b Add token refresh`, unpushed) differs from the recorded pointer (`97ee6b6`).
libs/network is detached (git describes the commit as `heads/main` because main points at it too).

### Known issues / notes
- **Hardened Runtime is off in Debug builds.** Xcode turns it off automatically while `ENABLE_PREVIEWS = YES` so that
  SwiftUI Previews work. Release builds are signed with `flags=0x10002(adhoc,runtime)`. This is standard Xcode behaviour
  and only matters for distribution (Phase 10).
- Release builds still carry `com.apple.security.get-task-allow` (Xcode injects it for ad-hoc signing). Archive/Developer ID
  export removes it — check in Phase 10.
- The `xcodeproj` needs both an `XCLocalSwiftPackageReference` and a file reference to `Packages/GitFuseCore`. Without the
  file reference, the scheme can't see the package's test bundle.
- No app icon yet (empty `AppIcon` set).
- Still unanswered (ask again in Phase 4): do the owner's real repos use git-lfs (not installed on this Mac), commit hooks
  (husky/pre-commit/ktlint), or commit signing (not configured globally)?

### Next
Phase 1: first launch, welcome (projects home), project tabs, GitLocator/GitRunner/CommandLog/ShellQuoting/RepoOpener,
Command log drawer. Start a fresh session with the Phase 1 prompt from `docs/PHASES.md`.

## Phase 1 — First launch, welcome, project tabs + git connection ✅ (2026-10-31)

Built from the re-planned Phase 1 prompt in `docs/PHASES.md` (the original "Tributary" prompt is a subset of it).

### Built
**GitFuseCore** (71 tests, Swift Testing; `swift test --package-path Packages/GitFuseCore` and the Xcode scheme both pass):
- `ShellQuoting`: argv → zsh/bash-safe command line (`$'…'` only for control characters) and `#!/bin/zsh` + `set -e`
  scripts that `cd` when the folder changes. Tests round-trip tricky arguments through real zsh and bash.
- `GitVersion` (parses `git --version`; minimum 2.38) and `GitLocator`: login-shell environment via
  `LoginShellEnvironment` (`$SHELL -l -i`, markers, 10 s timeout, falls back to `-l`, then to the app environment plus the
  usual tool folders), first `git` on that PATH or the Settings override, `xcode-select -p` before touching the
  `/usr/bin/git` stub, version check. Errors: not found, Command Line Tools missing, override not executable, unreadable
  version, too old.
- `CommandClassifier`: `readOnly` / `indexOnly` / `network` / `historyOrRemote` (allow-list; unknown means
  `historyOrRemote`) plus `isDestructive` (also catches abbreviated long options such as `--forc`).
- `Plan`, `PlanStep`, `RiskLevel`, `ApprovedPlan`: types and the guard only. Destructive steps need explicit confirmation
  at approval.
- `GitRunner` (actor) on top of `ProcessExecutor`: stdin `/dev/null`, `GIT_TERMINAL_PROMPT=0`, `GIT_EDITOR=false`,
  `GIT_OPTIONAL_LOCKS=0` for read-only commands, repo-redirecting variables (`GIT_DIR`, `GIT_WORK_TREE`, …) stripped,
  concurrent stdout/stderr draining, streaming callback, timeouts (120 s read-only/index, none for network/history),
  cancellation (SIGTERM, SIGKILL after 3 s, record notes a possible stale lock file), at most 8 processes at once.
  `historyOrRemote` commands only run as a step of an `ApprovedPlan`; anything else is refused and recorded as "not run".
- `CommandRecord` (start + finish) for every process, git or not, with accepted exit codes (so `symbolic-ref` exit 1 on
  a detached HEAD is an answer, not a failure). `CommandLog` (actor, per project or app-wide) with a snapshot + changes
  stream, `CommandLogStore` (JSON lines), `CommandLogGrouping` (groups, repo chips, search, background filter, Copy as
  script), `BufferedRecorder` (records collected before the project's log exists).
- `RepoOpener`: not found / not a folder / permission denied / not a repository / bare / owned by another user /
  git failed, all decided from file-system checks and exit codes; subfolder or `.git` → top folder; superprojects
  innermost first; branch or detached commit; submodules at every depth from `.gitmodules` with uninitialized ones.
- `SetupChecks` (global identity, SSH key pairs + `ssh-add -l` exit code, `git lfs version`), `SetupActions`
  (`xcode-select --install`), `RecentProjectsStore`, `ProjectID`, `AppPaths`, `FilePaths` (`realpath`-based).

**App**
- Welcome window: first-launch screen (board 9d) until a project is opened or "Skip for now"; then the projects home
  (board 9). Recents (20) with initials, branch, path, submodule count, last opened / "Open now", filter, ↩ / ⌥↩,
  context menu, missing folders marked with "Locate…", "Show this window when GitFuse opens", git status card with
  "Setup checks…" (sheet).
- Opening by ⌘O (multiple folders allowed), drag-and-drop onto any window, Open Recent menu. Native alerts for every
  open error, the "this is a submodule of …" question (open the outermost superproject or the submodule alone), and
  the git-not-found/too-old screen (Choose git…, Use git from PATH, Install Command Line Tools…, Check Again).
- Project windows as native tabs (`WindowRouter`, AppKit bridge): new projects join the current project window's tab
  group, an open project is focused instead of duplicated, ⌥ opens in a new window. Toolbar project switcher (board 9b)
  with ⌘1–⌘9; Project menu (Show/Hide Command Log ⇧⌘Y, Show in Finder, Copy Path, ⌘1–⌘9); Window menu (Welcome ⇧⌘1,
  App Command Log).
- Command log drawer (board 5) with a drag handle; collapsed bar shows the last command. App Command Log window for
  commands outside any project (shows background commands by default).
- Project area for now: name, path, branch, submodule summary, and an amber banner for uninitialized submodules with
  the exact command to copy.
- `DebugHarness` (Debug builds only): window snapshots and scripted opens; see CLAUDE.md → Build & test commands.

**Fixtures:** `work/android-app-uninit` (plain clone, 3 uninitialized submodules).

### Decisions
| Topic | Decision |
|---|---|
| Welcome layout | Board 9 (actions left, projects right). GitHub card → git status card. "New repository…" dropped |
| First-launch GitHub row | Replaced by an informational git-lfs row (never red) |
| Projects & windows | Native tabs; opening an open project focuses its tab; ↩ = open as tab, ⌥↩ = new window (welcome and switcher) |
| Relaunch | Standard macOS window restoration of project tabs (follows the system "Close windows when quitting" setting). The welcome window also opens when "Show this window…" is on or first launch isn't finished |
| Clone from URL | Later: Phase 4, as a one-step plan with `--recurse-submodules` |
| Uninitialized submodules | Warning + copyable command now; an "Initialize…" plan in Phase 4 |
| Recent projects | 20; missing folders are marked, never removed automatically |
| Minimum git | 2.38 (`merge-tree --write-tree`; still accepts Apple Git 2.39.5 from Xcode 16). Newer features must check `installation.version` |
| `fetch` | New `network` command class (CLAUDE.md rule 3 updated): `fetch` without local-ref refspecs, `ls-remote`, `remote update`, `remote show` |
| Commands outside projects | App-level log (`logs/app/`), Window › App Command Log |
| Displayed executable | `git` only when the login shell resolves `git` to the same binary; otherwise the full path. GitFuse's own environment variables appear in the expanded row, extra per-command ones inline |
| Log storage | `~/Library/Application Support/GitFuse/logs/<project-id>/YYYY-MM-DD.jsonl`, 30 days, 64 KB per stream (start + end). Successful background commands keep no output. The login-shell environment is never stored |
| Project ID | `<folder name>-<first 8 hex of SHA-256 of git's --show-toplevel>` |
| Preferences | UserDefaults (this Mac only). "Show in menu bar" and "Fetch every 15 minutes" are stored only |
| Command log footer | "Every command GitFuse ran, exactly as run. Output kept for 30 days." (board 5's "came from a plan you approved" isn't true for read-only commands) |

### Known issues / notes
- **Checked visually** through DebugHarness snapshots: first launch, projects home (incl. a missing project), two
  projects as tabs, restoration after a kill, switcher popover contents, drawer, uninitialized banner, superproject
  alert. **Not checked automatically:** NSOpenPanel, real drag-and-drop, menu shortcuts, alert texts and toolbar item
  contents (Liquid Glass doesn't render in snapshots). All are on the checklist below.
- SwiftUI delivers a restored window's `ProjectRef` after the view first appears; `ProjectWindowRoot` uses
  `.task(id: ref)` for that. Don't go back to `onAppear`.
- macOS 26 packs toolbar items to the leading edge; a `ToolbarSpacer` (behind `#available(macOS 26)`) keeps the log
  toggle on the right. The macOS 15 path compiles but hasn't run on a real macOS 15.
- `VSplitView` ignores the toolbar safe area (content slid under the toolbar), so the drawer is a SwiftUI split.
- `ownedByAnotherUser` (safe.directory) has no automated test (needs files owned by another account).
- SSH check only sees key pairs in `~/.ssh`; keys elsewhere (IdentityFile in ssh config) show as "No key pair"
  (informational). The identity check reads global config only; per-repo identity (includeIf) is a Phase 4 check.
- `CommandRecord` uses synthesized Codable (status JSON like `{"exited":{"_0":0}}`). New fields must be optional
  (or get custom decoding) so older log lines keep decoding.
- GitRunner streams output, but the drawer updates a row only at start and finish. Push/fetch in Phase 5 should stream
  into the log.
- The switcher's status dot is neutral until Phase 2 pointer health; "6 to push"-style badges arrive in Phase 2.
- ⌘1–⌘9 belong to the project switcher, so later Changes/Branches/Sequences toolbar tabs need another modifier
  (e.g. ⌃⌘1–3). An explicit "Reopen last projects" option (beyond macOS restoration) could join Settings in Phase 9.
- Xcode re-sorted two groups in `project.pbxproj` (Products/Packages); harmless.

### Manual test checklist
Setup: `Scripts/make-fixtures.sh` (fixtures in `$TMPDIR/gitfuse-fixtures`; `open "$TMPDIR/gitfuse-fixtures/work"` shows
them in Finder). Build and run the GitFuse scheme.

1. **First launch.** Quit GitFuse, run `defaults write com.aswinranjith.GitFuse didCompleteFirstLaunch -bool NO`,
   launch. Board 9d appears: Git found (`git 2.54.0 (Apple Git-157) · /usr/bin/git`), commit identity (View shows the
   values), SSH key with your key file, git-lfs gray "Not installed". Appearance Light/Dark/Auto switches immediately.
2. **Open by picker.** ⌘O → `work/android-app`. A project window opens: switcher "android-app", subtitle
   "feature/login · 4 submodules (1 nested)". The Command log shows "Open android-app" with 9 commands, all ✓.
3. **Exactly as in Terminal.** Hover a command → Copy command → in Terminal `cd` to `work/android-app` and paste: same
   output as the expanded row. Copy as script on the group → `pbpaste > /tmp/t.sh && zsh /tmp/t.sh` runs from anywhere.
4. **Open by drag.** Drag `work/android-app-uninit` from Finder onto the project window (or the welcome window). It
   opens as a second tab in the same window, with the amber "3 submodules aren't initialized" banner; Copy copies
   `git submodule update --init --recursive`.
5. **Tabs.** ⌘1/⌘2 switch tabs. The switcher lists both (⌘1/⌘2) plus other recents; ↑/↓ + ↩ works; ⌥↩ or
   "Open in new window" moves a project into its own window. ⌘O on `android-app` again focuses its tab (no duplicate).
6. **Submodule.** ⌘O → `work/android-app/libs/core`: alert "“core” is a submodule of “android-app”". "Open “android-app”"
   focuses that tab; "Open “core” Alone" opens core as its own tab. `libs/design-system/icons` mentions design-system.
7. **Errors.** ⌘O on a plain folder (e.g. `$TMPDIR/gitfuse-fixtures/remotes`) → "isn't a Git repository" with git's
   message. `remotes/android-app.git` → bare repository. A folder after `chmod 000` → "can't read" + Open Privacy
   Settings (then `chmod 755` it back). Failed opens appear in Window › App Command Log.
8. **Recents after relaunch.** ⌘Q, relaunch: the welcome window lists the projects with branch, path, submodule count
   and last-opened time. Filter narrows the list; ↩ opens; ⌥↩ opens in a new window; right-click → Show in Finder,
   Copy Path, Remove from Recents.
9. **Missing folder.** Quit, rename `work/android-app-uninit` to `…-moved`, relaunch: its row is dimmed "Folder not
   found". Double-click → Locate… → pick the renamed folder → it opens. Rename it back.
10. **Command log.** Drag the handle to resize; ⇧⌘Y hides/shows it; the `libs/core` chip shows only `-C libs/core`
    rows; search "symbolic" filters; "Background" shows hidden groups (e.g. "Restore project"); an expanded row shows
    output, "in ~/…" and `GIT_EDITOR=false GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0`.
11. **App Command Log.** Window › App Command Log: "Find git" (`/bin/zsh -l -i -c …` with "Output not kept…",
    `xcode-select -p`, `git --version`) and "Setup checks".
12. **git problems.** Quit, `defaults write com.aswinranjith.GitFuse gitPathOverride /nonexistent/git`, relaunch: the
    welcome window shows "Chosen git not found"; "Use git from PATH" fixes it. (Optional: Choose git… →
    `/opt/homebrew/bin/git` → the card shows 2.56.0 and command lines show the full path.)
13. **Show this window on launch.** Uncheck it, open a project, stop the app from Xcode and run again: the project tab
    comes back (restored) without the welcome window. Check it again → the welcome window shows on launch.
14. **Nothing written to repos.** `git -C "$TMPDIR/gitfuse-fixtures/work/android-app" status` is unchanged; GitFuse's
    files are only in `~/Library/Application Support/GitFuse/` (`logs/app`, `logs/<project-id>`, `recent-projects.json`).

### Next
Phase 2: repo tree sidebar with live status and pointer health. Start a fresh session with the Phase 2 prompt from
`docs/PHASES.md`.

## Phase 2 — Repo tree + live status ✅ (2026-11-01)

### Built
**GitFuseCore** (113 tests incl. one opt-in timing test; `swift test --package-path Packages/GitFuseCore` and the Xcode
scheme both pass):
- `RepoStatus`: parses `status --porcelain=v2 --branch -z --untracked-files=normal --ignore-submodules=all` (branch or
  detached, HEAD, upstream, ↑↓, upstream gone, staged/modified/untracked/conflicted counts; renames, unicode and
  newline paths). Every repo gets its own status, so the parent skips submodules and nothing is scanned twice.
- `RepoGraph` / `RepoGraphBuilder`: the submodule tree at every depth from each repo's `.gitmodules`, with each repo's
  git directory (`rev-parse --show-toplevel --absolute-git-dir`), uninitialized submodules kept as leaves. Replaces the
  opener's Phase 1 scan; `RepoAssessment` now carries the graph. An unreadable `.gitmodules` counts as no submodules.
- `PointerHealth` / `PointerChecker`: gitlinks from the parent's HEAD, index and upstream (`ls-tree`/`ls-files --stage`,
  literal pathspecs limited to the submodules), then in the submodule `rev-parse --verify --quiet`,
  `rev-list --left-right --count`, `for-each-ref --contains … refs/remotes/`, `merge-base --is-ancestor`. Missing data
  → `unknown` with a reason, never a guess. `PointerFactsCache` keeps ancestry facts forever and remote facts until the
  submodule's remote refs change, so a steady-state refresh runs only `status`. `PointerExplanation` has the plain-
  English text for tooltips and the detail pane.
- `ProjectStatusEngine` (actor): refreshes all repos or only the ones a change touched, in parallel (GitRunner caps
  processes at 8); requests arriving mid-refresh merge into one follow-up; file events debounced (0.5 s quiet, 3 s at
  most during continuous changes); `stop()` cancels. `ChangeClassifier` maps FSEvents paths to repos (innermost repo
  wins; in git directories only HEAD, index, refs, packed-refs, FETCH_HEAD, merge/rebase state count; objects, logs and
  `*.lock` are ignored; `.gitmodules`/`.git` changes rebuild the tree). `FileWatcher`: FSEvents, file-level, on the
  project folder plus git directories outside it.
- `ProjectHealthSummary`: counts + one headline (blocked → attention → unknown → "In sync"), stored with recent projects.
- Command log: `CommandRecordWindow` gives background records their own budget (2,000) next to the 5,000 for user
  actions; only failed background commands are written to disk. The drawer applies log changes in batches (~10/s).

**App**
- Project window = `NavigationSplitView`: sidebar | main area, Command log drawer under the main area.
- Sidebar (board 1): "All repos" with the change count; the tree (expanded, collapsible) with two-line rows: name +
  changed-file count; branch or red "Detached · a1b2c3d" chip, ↑↓, pointer health (icon + color + label, explanation in
  the tooltip); the root shows "N to record". Uninitialized rows say so. Legend (the design's three states plus any
  state present; collapsible) and "Fetched … · status … · git 2.54" footer.
- Main area: "All repos" shows the project checklist (changed files, push/pull, pointers, detached HEADs, uninitialized,
  unreadable) with the headline badge, or "Everything's in sync" (board 7b) when it is. A selected repo shows branch,
  commit, upstream ↑↓, last fetch, change counts, its pointer (state, explanation, recorded/staged/checked-out commits,
  on remote, what the parent's upstream records) and its submodules.
- Refresh: FSEvents (as above), when GitFuse becomes active (at most every 2 s), and Project › Refresh Status (⌘R, a
  user action that also re-reads the submodule tree).
- Welcome window: headline badge per project (live for open ones; closed ones keep the last known one, dimmed, with "as
  of" in the tooltip). Project switcher: status dot colored by the headline, subtitle "branch · headline".
- Command log header goes icon-only when the drawer is narrow (it now sits next to the sidebar).
- DebugHarness: sidebar/layer captures, `GITFUSE_DEBUG_SELECT`, `GITFUSE_DEBUG_HIDE_LOG`, `GITFUSE_DEBUG_DUMP_VIEWS`.

**Fixtures:** `work/pointer-lab` with one submodule per remaining pointer state (see CLAUDE.md).

### Decisions
| Topic | Decision |
|---|---|
| Refresh | 0.5 s after the last change (3 s max during continuous changes), only the repos that changed; plus on app activation; ⌘R for everything incl. the tree |
| Untracked files | Counted, `--untracked-files=normal` (a new folder counts once); ignored folders are skipped by git |
| Real monorepo timing | Allowed (read-only), **path not given yet** — run the timing test below when convenient |
| Sidebar rows | Two lines as in the mockup; explanations in tooltips |
| Unknown | Gray "?" + "unknown", tooltip says what's missing |
| New pointer states | `checkoutBehind` and `diverged` (amber) added (owner: "you decide" → recommendation). Detached/uninitialized are HEAD states shown next to pointer health |
| Background log | Last 2,000 in memory, only failures on disk |
| Welcome badges | Live for open projects, last known for closed ones (no status runs for closed projects) |
| Headline order | Blocked (unreadable, conflicts, backwards, unpushed, detached) before attention (to push, to record, stale checkouts, not initialized, to pull, changes) before unknown. So the fixture shows "1 detached" where board 9 shows "6 to push" |
| "Recorded" pointer | The parent's last commit; a different index entry is reported as "staged" |
| Parent's backwards check | Against the parent branch's upstream; skipped (not unknown) when the branch has no upstream |
| Detached rows | No "↑– ↓–" (nothing to compare with; saves room for the chip) |

### Timings (synthetic monorepo: 41 repos, ~60k files, built in the scratchpad)
| Refresh | Time | Commands |
|---|---|---|
| Open (tree) | 0.13 s | 44 |
| First full refresh | 1.06 s | 164 (root status 0.75 s cold) |
| Later full refresh | 0.36 s | 44 (one status each + the parent's gitlinks) |
| One submodule | 0.011 s | 1 |
| Root only | 0.25 s | 4 |

On a real monorepo: `GITFUSE_BENCH_REPO=<path> swift test --package-path Packages/GitFuseCore --filter StatusPerformance`
(read-only; uses your git config, so `core.fsmonitor`/`core.untrackedCache` apply if you use them).

### Known issues / notes
- **Not measured on the owner's monorepo** (no path yet). The root repo's status dominates; for very large trees,
  `core.fsmonitor=true` + `core.untrackedCache=true` in the owner's own config would help (GitFuse never sets them).
- **Snapshots:** NavigationSplitView content doesn't draw through `cacheDisplay` of the window and the sidebar is a glass
  panel; DebugHarness composites the sidebar's hosting views separately. In that capture primary text looks dark and
  colors in the key window look gray — verify colors on screen (checklist). Toolbar items still don't render.
- **Layout gotcha:** never put `fixedSize(horizontal: false, vertical: true)` text in a non-scrolling part of the sidebar:
  the window's zero-width minimum-size pass made the whole window 3,664 pt tall.
- Gitlinks that aren't listed in `.gitmodules` aren't found (finding them means listing every file).
- Linked worktrees: their common git directory's refs aren't watched; the activation refresh catches up.
- Merge/rebase in progress isn't shown yet (Phase 4 pre-flight). Uninitialized submodules' recorded pointers aren't shown.
- The Phase 1 launch-time branch check of closed recent projects (one `symbolic-ref` each) still runs; decision 8 only
  stopped status runs. Remove it if "no git at all for closed projects" was meant.
- Pointer explanations suggest no commands yet (the fixes become one-click plans in Phase 4).
- During this phase a test copy launched without `-ApplePersistenceIgnoreState` restored the owner's portfolio and sift
  tabs (read-only open commands ran on them), and one copy ran briefly without isolation (read-only branch checks of
  recent projects; nothing was written: Application Support files unchanged). CLAUDE.md now says to always pass it.

### Manual test checklist
Setup: `Scripts/make-fixtures.sh` (fixtures in `$TMPDIR/gitfuse-fixtures`). Build and run the GitFuse scheme.

1. **Sidebar.** Open `work/android-app`. Sidebar: "All repos · 7 changes"; android-app `1`, feature/login ↑0 ↓0,
   amber "1 to record"; libs/core `2`, ↑1 ↓0, amber "not recorded"; libs/network `1`, red "Detached · 0ee96c5", green
   "in sync"; libs/design-system clean, "in sync"; icons `3`, "in sync". Colors are green/amber/red as described, each
   with an icon. Hover each label: plain-English tooltip.
2. **Overview.** "All repos" selected: android-app, "feature/login · 5 repos", red "1 detached" badge, checklist
   (7 changed files in 4 of 5 repos · 1 to push · 1 not recorded · 1 detached HEAD libs/network).
3. **Repo details.** Click libs/core: branch, commit, upstream origin/feature/login ↑1 ↓0, last fetch "not since it was
   cloned", 2 modified, pointer "not recorded" with "1 commit ahead". Click icons: "Submodule of libs/design-system
   (nested)".
4. **Live update.** In Terminal: `echo x >> "$TMPDIR/gitfuse-fixtures/work/android-app/libs/design-system/src/Colors.kt"`.
   Within ~1 s design-system shows `1` and All repos `8 changes`. `git -C … checkout -- src/Colors.kt` → back to clean.
5. **Commit in Terminal.** `cd "$TMPDIR/gitfuse-fixtures/work/android-app/libs/design-system/icons" && git add -A &&
   git commit -m icons`: within ~1 s the icons row loses its `3`, shows ↑1 and amber "not recorded" (design-system
   doesn't record the new commit yet). Run `Scripts/make-fixtures.sh` afterwards to reset.
6. **Every state.** Open `work/pointer-lab`: unpushed (red), backwards (red), behind (amber), diverged (amber), missing
   and unfetched (gray unknown); headline "1 pointer backwards"; legend lists all seven states. Select libs/backwards:
   the explanation names both commits and origin/main.
7. **Responsiveness.** While refreshing (⌘R), scroll the sidebar and resize the window: no beachball. The footer shows
   a small spinner during the refresh.
8. **Background log.** Command log › Background shows "Refresh status · …" groups; without it they're hidden ("N
   background commands hidden").
9. **Badges.** Welcome window (⇧⌘1): pointer-lab "1 pointer backwards", android-app "1 detached". Close android-app's
   tab: its badge dims and the tooltip says "as of …". Project switcher: red dots and "feature/login · 1 detached".
10. **Uninitialized.** Open `work/android-app-uninit`: banner + rows "not initialized"; select one → the single
    `git submodule update --init --recursive -- libs/core` command with Copy.
11. **Activation.** Change a fixture file while GitFuse is in the background, switch back: updated immediately.
12. **Dark/light.** Switch appearance: badges, chips and the legend stay readable.

### Next
Phase 3: flat changes list + diffs + staging (the main area's checklist becomes the changes list). Start a fresh
session with the Phase 3 prompt from `docs/PHASES.md`. Still open from Phase 2: the monorepo timing run.

## Plan change (2026-11-01)

After Phase 2 the owner asked whether GitFuse is still a GitHub Desktop / Sourcetree-style client. It is; the plan
lacked some everyday client features. `docs/PHASES.md` now has: discard in Phase 3; create / switch / delete branches in
Phase 6; new **Phase 5b — History** (commit list with graph, commit details) and **Phase 6b — Stash and conflicts**.
Phases keep their numbers. Tags and drag-to-stage stay for later.

## Phase 3 — Changes list, diffs, staging, discard ✅ (2026-11-01)

The owner asked for this phase to be built without a question round ("make the decisions you think are best; usage
should be as easy as possible"). Decisions below were made on that basis.

### Built
**GitFuseCore** (126 tests):
- `RepoStatus` keeps every entry as a `FileChange` (path, original path for renames, X/Y letters, modes; kind, staging
  state none/partial/full, conflict). Status now uses `--untracked-files=all` so each new file can be listed, staged and
  diffed.
- `DiffParser`: git's unified patch format into files, hunks and numbered lines; new/deleted/renamed/binary/mode
  changes, `\ No newline`, CRLF, invalid UTF-8 (shown with replacement characters), C-quoted paths. Every hunk keeps its
  exact bytes, so a one-hunk patch is byte-identical to what git printed. `NumstatParser` for `--numstat -z`.
- `DiffLoader`: staged (`diff --cached --find-renames`), unstaged, untracked (`diff --no-index -- /dev/null <file>`),
  with explicit format options (`--no-color --no-ext-diff --no-textconv --no-relative --src-prefix=a/ --dst-prefix=b/`)
  so the owner's diff settings can't change the output; diffs over 32 MB aren't parsed.
- `Stager`: `add --`, `restore --staged --` (or `rm --cached` before the first commit), one hunk with
  `apply --cached [--reverse] <patch file>`; patch files are kept in `Application Support/GitFuse/patches/` for 30 days
  so the logged command can be re-run. All `--literal-pathspecs`, all `indexOnly`.
- `Discarder`: a destructive plan per selection (`restore --source=HEAD --staged --worktree`, `clean -f` for new files,
  `rm --cached` first before a repo's first commit) and `backUp`, which copies every affected file into one folder
  ("GitFuse discarded <project> <time>") and moves it to the Trash. `ApprovedPlan.run` runs steps in order and stops at
  the first failure (the Phase 4 plan engine builds on it).
- Pointer reports carry the commits a pointer move adds/drops (`log -z --format=…`, cached); the engine adds per-file
  line counts (`diff HEAD --numstat`, limited to the changed paths) and a per-repo revision counter.

**App**
- Main area = changes list | diff (resizable), Command log below. Sidebar selection narrows the list to one repo.
- Changes list (board 1): header checkbox + "7 files · 1 pointer · 4 repos" + Collapse all + filter; a section per repo
  (checkbox, name, branch or Detached chip, counts); file rows (checkbox, M/A/D/R/U badge, folder dimmed + file name,
  +/− counts or "new"); pointer rows ("libs/core +1 commit", newest subject, health label). Checkbox = in the next
  commit (staged); mixed = partly. Space toggles the selection, Delete asks to discard, right-click: Stage, Unstage,
  Discard Changes…, Show in Finder, Open, Copy Path.
- Diff (AppKit `NSTableView`, drawn rows): old/new line numbers, +/− lines on green/red, hunk bars with a checkbox
  (checked = staged), "Staged" / "Not staged" sections when a file has both, messages for binary / mode / pure rename /
  too large / conflicts; ⌘C copies selected lines. Header: file name, location, +/−, Stage/Unstage File, Discard,
  Show in Finder. Reloads whenever the repo's status changes.
- Pointer detail: explanation, recorded vs checked out, the commits recording it adds (or would drop), Stage Pointer,
  Open the submodule. Staging is disabled when it would move the pointer backwards.
- Several rows selected: Stage All / Unstage All / Discard….
- Discard sheet: the files, the exact commands, "a copy goes to the Trash first", red Discard button.
- Nothing selected: the Phase 2 overview (All repos) or the repo details (sidebar repo).
- Default project window 1320 × 820.

### Decisions
| Topic | Decision |
|---|---|
| Staging model | Checkbox = staged in git's index (what the terminal sees too). Files, whole repos, pointers and single hunks; no line-level staging yet |
| Diff style | Unified only; staged and unstaged shown as two sections when a file has both. Split view later (Phase 9 polish) |
| Untracked files | `--untracked-files=all` (each new file is a row); ignored folders are still skipped |
| Large diffs | Over 32 MB: not parsed, message instead. Below that, the AppKit table handles any line count |
| Binary / mode / rename | One-line messages; no image preview yet |
| Keyboard | ↑/↓ moves, Space stages/unstages the selection, Delete → discard confirmation, ⌘C copies diff lines. Design's ⌘J/⌘K not used (⌘K is the Phase 7 quick run) |
| Discard | Confirmation sheet with the commands; copies to the Trash first (like GitHub Desktop); runs as an approved destructive plan |
| Pointer staging | `git add <submodule>`; blocked when the checkout is behind/diverged or the recorded commit is missing |
| Diff loading | Background action "Show diff of …" (hidden in the log by default) |
| Phase plan | History (5b) and Stash + conflicts (6b) added; discard in 3; branch create/switch/delete in 6 |

### Timings (same synthetic monorepo as Phase 2)
Warm full refresh 0.40 s (46 commands), one submodule 0.012 s, root only 0.27 s. Line counts are limited to the changed
paths; without that, a warm refresh took 0.64 s.

### Known issues / notes
- Verified on screen through DebugHarness: list, diff, pointer detail, discard sheet, and staging through the checkbox
  code path (`GITFUSE_DEBUG_STAGE_SELECTED`; git then showed the file staged and the log showed the exact `git add`).
  Real mouse clicks, Space/Delete keys, context menus and drag-resizing the list aren't automated — checklist.
- No line-level staging, no split diff, no syntax highlighting, no image diffs, no word-level highlights.
- Conflicted files only show a message (Phase 6b). Untracked nested repositories ("dir/") can't be diffed or discarded.
- A file that is both staged and changed again shows two sections; staging a hunk of a renamed file uses the rename
  patch as git printed it.
- Discarding copies files to the Trash with a plain file copy (not a git command), so the copy isn't in the Command log;
  the git commands are.
- The Command log shows `--literal-pathspecs` on path commands (it is what runs; it stops `*` or `:` in file names from
  acting as patterns).
- The Phase 2 open items still apply (monorepo timing not run; closed-project branch check).

### Manual test checklist
Setup: `Scripts/make-fixtures.sh`, run the GitFuse scheme, open `$TMPDIR/gitfuse-fixtures/work/android-app`.

1. **List.** Middle column: android-app (pointer row "libs/core +1 commit · Add token refresh · not recorded",
   LoginScreen.kt +2 −1), libs/core (Session.kt, TokenRefresher.kt), libs/network (Detached chip, RetryInterceptor.kt),
   libs/design-system/icons (3 new files, "new"). Header "7 files · 1 pointer · 4 repos".
2. **Diff.** Click TokenRefresher.kt: numbered diff, one hunk bar. Scroll, select lines, ⌘C, paste in a text editor.
3. **Stage a file.** Click its checkbox: checked; the section and header boxes turn "partly"; the hunk bar is checked.
   In Terminal `git -C …/libs/core status --short` shows `M ` (staged). Click again → unstaged.
4. **Stage a hunk.** In Terminal add a line at the end of Session.kt (so it has two hunks). Select Session.kt, check
   only the second hunk: the diff splits into "Staged" and "Not staged"; the file checkbox is "partly".
5. **Keyboard.** Select two files with ⇧-click, press Space: both staged; Space again: both unstaged.
6. **Section and all.** Click a repo section's checkbox: its files are staged. Click the header checkbox: everything
   that can be staged is staged (the pointer too).
7. **Pointer.** Click the libs/core pointer row: explanation, recorded 97ee6b6 vs checked out c16240b, "Recording it
   adds 1 commit: Add token refresh". Stage Pointer → `git -C … diff --cached` in android-app shows the libs/core bump.
   Open pointer-lab: libs/behind's pointer row can't be checked (tooltip explains the backwards move).
8. **New file.** Click ic_lock.xml: all-green diff; check it → staged as a new file.
9. **Discard.** Right-click LoginScreen.kt → Discard Changes…: sheet with the file and
   `git --literal-pathspecs restore --source=HEAD --staged --worktree -- app/src/main/java/LoginScreen.kt`. Discard: the
   file leaves the list; the Trash has "GitFuse discarded android-app …" with the edited LoginScreen.kt. Discard a new
   icon file too (uses `git clean -f`).
10. **Filter and sidebar.** Type "kt" in Filter files; click libs/core in the sidebar: only its section remains.
11. **Live.** Edit a file in an editor: it appears/updates within ~1 s; a shown diff reloads.
12. **Log.** Each stage/unstage/discard is a visible group with its exact command; "Show diff" groups are Background.

### Next
Phase 4: plan engine + cascade commit (the commit panel). Start a fresh session with the Phase 4 prompt.

## Phase 4 — Plan engine + cascade commit ✅ (2026-11-05)

### Built
**GitFuseCore** (133 tests):
- Plans get **stages** (one per repository, several commands each) and `script()` for "Copy as script".
- `PlanRunner` (actor): runs an approved plan step by step through `GitRunner` (no timeout), streams output, stops at the
  first failure (later steps become "not run"), `run(from:)` retries from the failed step, `stop()` stops the running
  command. All commands of a run go under one Command log action.
- `CommandExplanation`: plain-English text for `-C`, the subcommand, `-m`, `-c`, `--`, `--literal-pathspecs`… (the plan
  card's dotted-underline tooltips).
- `CommitPlanner`: commits **exactly what's staged** in each repository, **deepest first** (ties in tree order); each
  parent of a committed submodule gets `git add -- <submodule>` + its commit, up to the root (pointer-only stages get the
  message "Bump <names>"). Repos can be left out; "record them too" adds a submodule's existing unrecorded commits.
- Pre-flight checks: detached HEAD (**blocks until the owner picks**: create a named branch or switch to a branch already
  at that commit), merge/rebase/cherry-pick/revert in progress (blocks), conflicts (blocks), empty message (blocks),
  a pointer that would move backwards (checkout behind/diverged; blocks), a pointer GitFuse can't verify (attention),
  the parent's upstream recording a newer submodule (attention), no `user.email` (attention), hooks that will run
  (info), changes left out of the commit and unrecorded submodule commits (attention, with one-click fixes).
- `CommitProbe` (read-only): `config --get user.email`, operation markers in the git directory, branches at HEAD
  (`for-each-ref --points-at HEAD`), hooks via `rev-parse --git-path hooks` (honours `core.hooksPath`).

**App**
- **Commit box** under the changes list: "What did you change?", "Commit across N repos…" (⌘↩). Disabled until something
  is checked and a message is written. Nothing runs from it: it opens the plan.
- **Plan sheet** (boards 2 and 2b): header ("Commit across 5 repos", message, command count, "Nothing has run yet");
  pre-flight cards with fixes (branch name field + Create Branch / Switch to <branch>, Record them too, Include, Leave
  out); passed checks; numbered steps per repo with branch (or "detached → feature/login"), file/pointer badge, hooks,
  include switch, editable message, pointer rows ("icons +1 commit — its commit from this plan"), commands with hover
  explanations; Copy as script / Cancel / Run N steps.
- **Run**: re-reads status and facts first; if the plan changed (staged/committed elsewhere meanwhile) it shows the new
  plan with "Something changed… review it again" instead of running. Then steps go pending → running → done, with
  segments, live output, durations and each repo's new commit hash.
- **Failure**: "Stopped at step 2 of 8", which repos are committed and which still point at old commits, git's/the hook's
  output (Copy output), "changes are still staged; commits that finished are kept", **Retry from step N**. Stop while
  running.
- Success clears the message; the changes list and sidebar update through the normal refresh.

### Decisions
| Topic | Decision |
|---|---|
| Branch habit | Each submodule is its own repo with its own branches (owner's Flutter monorepo); **no branch-mismatch warnings** |
| Detached HEAD | Ask every time: create a branch (owner types the name) or switch to a branch already at HEAD |
| Messages | One message pre-fills every repo; each is editable in the plan. Pointer-only repos default to "Bump <submodules>" |
| Parent message | Just the owner's text (no submodule list) |
| Commit box | Under the changes list (GitHub Desktop style); per-repo messages in the plan sheet. The design's right-hand panel isn't used |
| What's committed | Exactly what's checked (staged); parents record committed submodules automatically. No `git add` of files in the plan |
| Hooks / signing | Hooks run normally (never `--no-verify`); no signing in use |
| Failure | Stop, explain, keep finished commits, Retry from the failed step. No skip. Undo is Phase 9 |
| Order | Deepest first; among equal depth, tree order (`.gitmodules` order) |

### Verified
- Tests on fixture copies: the login feature across icons, design-system (pointer only), network (detached → new
  branch), core and the parent; every parent records exactly its submodule's new HEAD; a failing pre-commit hook stops at
  libs/core, keeps icons' commit, doesn't run the rest, and Retry finishes; a backwards pointer blocks; leaving repos
  out and recording existing commits; operation-in-progress blocks; probes are read-only.
- In the app (DebugHarness `GITFUSE_DEBUG_COMMIT[_RUN]`): the review sheet, a full run (git afterwards: icons fbedebd,
  core 82cc5a8, network on feature/login 68b53b5, design-system "Bump icons" 310aafd, parent records all three) and the
  failure sheet with a ktlint-style hook.

### Known issues / notes
- Real clicks, typing in the sheet and keyboard shortcuts aren't automated (checklist).
- "Then check & push" from board 2 is Phase 5. Undo ("Undo steps 1–3…") is Phase 9.
- A merge in progress blocks committing (even though a commit would conclude it); finishing merges in-app is Phase 6b.
- Missing `user.email` is only a warning: git may guess an address from the Mac's name.
- If the owner stages more files in Terminal while the sheet is open, Run shows the updated plan instead of running.
- A test copy with a sheet open ignores `terminate`; the harness falls back to `forceTerminate` (CLAUDE.md).

### Manual test checklist
Setup: `Scripts/make-fixtures.sh`, run the GitFuse scheme, open `$TMPDIR/gitfuse-fixtures/work/android-app`.

1. **Box.** With nothing checked the button says "Commit" (disabled) and "Check the changes you want to commit".
2. **Check the feature.** Check the android-app, libs/core, libs/network and icons sections. Type "Login: token refresh +
   retry on 401". The button reads "Commit across 5 repos…". Press ⌘↩.
3. **Plan.** 5 steps: icons, libs/core, libs/network, libs/design-system (pointer only, "Bump icons"), android-app
   (1 file + 3 pointers). Red card: libs/network detached; Run is disabled. Hover dotted words in a command.
4. **Fix.** Type "feature/login", Create Branch: the card turns green ("moves onto feature/login"), step 3 starts with
   `git -C libs/network switch -c feature/login`. Edit libs/core's message.
5. **Run.** Steps turn green with commit hashes; "Committed 5 repos". In Terminal: `git -C …/android-app log -1`,
   `git -C … ls-tree HEAD libs/` matches each submodule's `git rev-parse HEAD`; libs/network is on feature/login.
6. **Copy as script** (before running, on fresh fixtures): paste into a file; it's the same commands with `set -e`.
7. **Failure.** Fresh fixtures; add `.git/modules/libs/core/hooks/pre-commit` (`exit 1`, executable); commit the feature:
   stops at libs/core with the hook's output; icons committed; "Retry from step 2" fails again; delete the hook; Retry:
   finishes.
8. **Backwards.** Open `work/pointer-lab`; in Terminal add a file in libs/behind and stage it; commit: red "Recording
   libs/behind would move its pointer backwards", Run disabled; "Leave libs/behind out" removes it.
9. **Left out.** Only check LoginScreen.kt: plan has android-app only, with "libs/core has 1 commit android-app doesn't
   record" → Record them too adds `git add -- libs/core`.
10. **Changed meanwhile.** Open the plan, then stage another file in Terminal, press Run: "Something changed…" and the
    updated plan.
11. **Log.** The Command log shows one "Commit across 5 repos" group with every command and its output.

### Next
Phase 5: fetch / pull / push readiness / ordered push. Start a fresh session with the Phase 5 prompt from `docs/PHASES.md`.

## Phase 5 — Fetch, pull, push readiness, ordered push ✅ (2026-11-05)

Built without a question round (owner: "build all phases, take decisions yourself").

### Built
- **Core** (`Sync/Sync.swift`, 147 tests): `Fetcher` (`fetch --prune --no-recurse-submodules` per repo with a remote,
  parallel); `PullPlanner` (root: `merge --ff-only @{upstream}` after fetching; every submodule: forward-only to the
  commit its updated parent records, `merge --ff-only <commit>` on a branch or `switch --detach <commit>` when detached;
  repos with local commits are left alone and reported); `PushPlanner` (readiness checks + order); `SecretScanner`
  (AWS, Google API, GitHub, Slack, Stripe live, OpenAI/Anthropic, Firebase server keys, private keys; masked);
  `PushRejection` (fetch, incoming commits, `merge-tree --write-tree` prediction, rebase or merge fix plan).
  `DiffParser` now takes paths from the `diff --git` header (binary/mode-only diffs).
- **App**: toolbar **Fetch all** (spinner) / **Pull all** / **Push… ↑N**; one shared `PlanRunController` for commit,
  pull, push and fix plans; **Pull** and **Push** sheets (board 3: checks with badges, masked secret excerpt +
  "Not a secret", "What leaves this Mac" table, push order with commands, Cancel / Push N repos / Push anyway);
  **rejected push** (board 7c: git's message, the remote's new commits, clean/conflict prediction, Rebase|Merge fix,
  Run fix, then the rest of the push continues); **Push…** button on the finished commit sheet; **auto-fetch every 15
  minutes** per open project when the Phase 1 preference is on (default on), logged as "Auto-fetch".

### Decisions
| Topic | Decision |
|---|---|
| Pull strategy | Fast-forward only; repos that diverged are reported (merge/rebase in Branches) |
| Submodules after pull | Moved forward to exactly what the updated parent records; never backwards; local commits → left alone + warning; git refuses to overwrite local edits (plan stops, nothing lost) |
| Submodule ahead of what's recorded | Left as is (pointer health shows it); Pull all follows the parent's pointers, not each submodule's upstream |
| New branches | First push uses `-u` (sets upstream) |
| Parents | Push with `--recurse-submodules=check` (git refuses if a recorded commit isn't on the remote) |
| Secrets | Fixed list of well-known key formats in added lines; blocks; "Not a secret" for this push only (not remembered) |
| Large files | Warn > 5 MB, block > 100 MB |
| Amber warnings | "Push anyway" allowed; red blocks always |
| Rejected push | Explain + fix plan; default Rebase (Merge selectable); never force-push |
| Auto-fetch | Every 15 minutes while a project is open, if the preference is on; skipped while a sheet is open |

### Verified
Tests on private fixture remotes: fetch of 5 repos; commit + ordered push (remote branches equal local HEADs); secret
blocking + "not a secret" + large-file warning; rejected push → analysis → rebase fix → pushed; pull moves libs/network
to the parent's new pointer and keeps a local edit; pull stops instead of overwriting a local edit. In the app: readiness
sheet with a planted Google key, a full push (5 remotes match), and the rejected-push sheet with a teammate's commits.

### Known issues
- "Not a secret" isn't remembered between pushes. No "move secret to local.properties & amend" fix (board 3) yet.
- No "Add to .gitignore" fix for leftovers. Incoming-commit file counts (board 7c) aren't shown.
- Fetch progress is per action, not per repository (it's fast; the log shows each fetch).

## Phase 5b — History ✅ (2026-11-05)

### Built
- **Core** (`History/History.swift`): `HistoryLoader.load` (`log -z --topo-order --format=%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%s`,
  paged 200 at a time; current branch, or `--branches --remotes --tags HEAD`), refs from `for-each-ref` (annotated tags
  peeled; GitFuse's own refs excluded), `details` (`show -s --format=%B` + the patch against the first parent with the
  standard diff options); submodule pointer moves become `PointerBump`s with the commits added/removed (read in the
  submodule); `HistoryGraph.layout` assigns lanes (through / into / out per row). `DiffParser` reads the `index` line's
  mode (gitlinks).
- **App**: toolbar **Changes | History | Branches** (⌃⌘1/2/3, also in the Project menu with Fetch ⇧⌘F, Pull ⇧⌘P,
  Push ⇧⌘U). History: commit list with the drawn graph, ref chips (current branch, local, remote, tag), author, relative
  date, hash, filter (message/author/hash), All branches, "Load 200 more"; commit detail: subject, author, date, body,
  pointer moves as commit lists, changed files with +/−, read-only diff. Sheets now live on the window, so commit/pull/push
  work from any view.

### Decisions
| Topic | Decision |
|---|---|
| Scope | Current branch by default; "All branches" adds local, remote branches and tags |
| Paging | 200 commits per page, loaded as you scroll |
| Search | Filters the loaded commits (message, author, hash prefix) |
| Repo | Follows the sidebar (All repos → the root) |
| Actions | Read-only (copy hash/subject); checkout/cherry-pick from history come with Branches |
| Merges | Diff against the first parent |

### Known issues
- Search doesn't query git for commits not yet loaded. No path filter ("history of this file").
- Graph lines are drawn per row; very wide graphs (many parallel branches) get wide.

## Phase 6 — Branches, drag-and-drop, create / switch / delete ✅ (2026-11-05)

### Built
- **Core** (`Branches/Branches.swift`): `BranchLoader` (local + remote-tracking branches via `for-each-ref`, ahead/behind
  per upstream, commits not on HEAD for cherry-picking); `BranchPlanner.predict` (up to date / fast-forward / clean /
  N conflicts / not possible, from `merge-base --is-ancestor` and `merge-tree --write-tree --name-only -z`, nothing touched)
  and `BranchPlanner.plan` for merge, rebase, fast-forward, switch-and-merge, push, update (`merge --ff-only`, or
  `fetch . <remote>:<branch>` for a branch that isn't checked out), cherry-pick, switch, check out a remote branch,
  create (optionally also in submodules), delete (`-d`; `-D` destructive) and bump a submodule to its upstream.
- **App**: Branches view (⌃⌘3): Local and Remote columns of cards (name, HEAD, ↑↓, last commit); **drag** a card onto
  another (merge / rebase / fast-forward / update / push), a **commit chip** onto the current branch (cherry-pick), a
  **submodule** onto "Latest on remote" (bump + stage the pointer); **two-click** (click source, click target; Esc
  cancels), **right-click** menus and **double-click to switch**. Each opens a drop menu with predictions, then an
  **action plan card** (shared sheet for single-plan actions: prediction, commands with explanations, Copy as script,
  red "I understand" confirmation for destructive steps, live progress, Retry, "Delete Anyway…" after `-d` refuses).
  New Branch… (⇧⌘B): name, start point, switch to it, also in selected submodules. Gesture help panel on the right.
- DebugHarness: appearance-correct captures and a composite capture (macOS 27 scroll views); `GITFUSE_DEBUG_MODE`,
  `GITFUSE_DEBUG_BRANCH_MERGE`.

### Decisions
| Topic | Decision |
|---|---|
| Across submodules | Off by default (owner's submodules have independent branches); offered for "New branch" only |
| Merge | `merge --no-edit <branch>`: fast-forward when possible, merge commit otherwise |
| Update | Fast-forward only, also for branches that aren't checked out |
| Cherry-pick | Only onto the current branch |
| Delete | Local only, `-d` first; `-D` only after git refuses, with an explicit destructive confirmation. Remote branches are never deleted |
| Conflicts | A merge/rebase/cherry-pick that conflicts stops the plan with git's output; resolving is Phase 6b |
| Drag payload | Plain-text payloads (no custom pasteboard type) |

### Known issues
- Drag-and-drop, two-click and context menus aren't automated (checklist); plans and predictions are tested.
- No branch rename; no remote branch deletion; no tags UI.

## Phase 6b — Stash and conflicts ✅ (2026-11-05)

### Built
- **Core** (`Conflicts/StashAndConflicts.swift`): `RepoOperation` (merge / rebase / cherry-pick / revert in progress, from
  the git directory's marker files; the status engine reports it per repo) with **continue** plans (`commit --no-edit`;
  `GIT_EDITOR=true git rebase|cherry-pick|revert --continue`) and **abort** plans (destructive); `Stasher` (list via
  `stash list -z --format=`, stash push with a shared message across repos, apply / pop / drop); `ConflictFile` (parses
  conflict markers incl. diff3 bases and CRLF files, resolves each block as yours / theirs / both). Plan steps can now
  carry per-command environment variables (shown inline in the plan, script and log).
- **App**: an **operation banner** above the changes list ("A merge is in progress in libs/core · 2 files have
  conflicts", Abort… / Continue… once resolved); the **conflict editor** for conflicted files (each conflict with
  Yours / Theirs side by side, a Yours | Theirs | Both choice, Open in Editor, Mark Resolved = write the file + `git add`);
  the **Stash sheet** (⌥⌘S or the tray button in the changes header): stash selected dirty repos with one message
  (new files included by default), and Apply / Pop / Drop… for every repo's stashes.

### Decisions
| Topic | Decision |
|---|---|
| Stash across repos | One "stash" action for any selection of dirty repos, same message, each repo its own stash |
| Untracked files | Included by default (`--include-untracked`), switchable |
| Apply / Pop | Without `--index` (more robust); staged state isn't restored separately |
| Drop / Abort | Destructive: need the explicit confirmation |
| Conflict editor | Two-way with markers (yours / theirs / both per block); diff3 bases are parsed but not shown; anything finer → Open in Editor |
| Continue | Keeps git's prepared message (no editor) |
| Writing the file | The editor writes the resolved file directly (not a git command); the `git add` that marks it resolved is logged |

### Known issues
- No external merge tool launch (`git mergetool` is interactive); "Open in Editor" opens the file with its default app.
- Binary conflicts: only "Open in Editor".
- Stash list per repo; no "apply the same stash message in every repo" grouping.

## Phase 7 — Sequences + ⌘K quick run ✅ (2026-11-05)

### Built
- **Core** (`Sequences/Sequences.swift`): `GitSequence` (name, steps, last values, toolbar flag, ⌃⌥ shortcut, scope
  this project / all projects, last run) and `SequenceStep` (git command / GitFuse action fetch all · pull all · push /
  pause; targets parent · all repos · chosen repos; order parent-first or children-first; if it fails stop / go on).
  `SequenceExpander`: tokenizes a typed command like a shell (quotes, backslashes) **without running a shell**, fills
  `{variables}` and the `{repo}` `{branch}` `{date}` built-ins inside single arguments (so a value can never become
  extra arguments), validates values for branch names, and expands the dry run per repo in run order.
  `SequenceStore`: `~/Library/Application Support/GitFuse/sequences/<project>.json` + `all-projects.json`; two examples
  (Start feature branch, Morning update) are seeded the first time.
- **Run** (`SequenceRun`): dry run with the values first; Run (⌘↩) goes step by step through the plan engine, every
  command under one Command log action ("Start feature branch — 7:03 PM"). Pauses wait for Continue / Skip; **pushes,
  pulls and destructive steps always stop** and show their commands (Pull all / Push actions run the full readiness
  checks); Stop at any time; a failing step stops the run unless it's set to go on.
- **UI**: a Sequences tab (⌃⌘4: list, editor saved as you type, "What will run" with preview values), the run sheet
  (progress bar, per-command status and failure output), a toolbar Sequences menu, a Sequences menu bar menu with
  ⌃⌥1–9, and the **⌘K palette** (search sequences and actions, inline variable fields, ↩ run, ⌘↩ preview first).
- The toolbar's branch subtitle now sits under the project name (as in the design), so all toolbar buttons fit at the
  default width.

### Decisions
| Topic | Decision |
|---|---|
| Storage | Per project + "All projects" JSON in Application Support; no export/import yet |
| Variables | Free text like `{name}` + built-ins `{repo}` `{branch}` `{date}`; validated with branch-name rules (no spaces, `..`, `~^:?*[\`, …) |
| Git steps | Any git subcommand (no allowlist), typed as a command line; stored as an argument list; quoting shown exactly in the preview |
| Approval | Approving the dry run approves the run; pushes, pulls and destructive steps still stop and ask at their step (the design's "Always asks") |
| Destructive steps | The dry run needs the "can't be undone" confirmation before Run is enabled |
| Push in a sequence | The "Push" action = full readiness check; a raw `git push …` step shows its commands and asks |
| Push… for new branches | Unchanged: Push… publishes a new branch only if it has commits the remote lacks (a raw `push -u` step publishes an empty new branch) |
| Shortcuts | ⌃⌥1–9, app-only (menu shortcuts, not system-wide) |
| Record from log / Save last action as sequence | Later |
| Drag to reorder steps | Move Up / Move Down in each step's ⋯ menu instead (drag later) |
| Undo snapshot before history-changing steps | Comes with Phase 9's undo snapshots |

### Verified
- 6 sequence tests (tokenizer, variables + validation, expansion order and built-ins, storage + seeding, a run through
  the plan engine on fresh fixtures, which steps always ask).
- On fixtures: ran "Start feature branch" with `{name}=signup-flow`: fetch in 5 repos → `switch -c feature/signup-flow`
  → pause → push stopped to ask → `push -u origin feature/signup-flow`; the branch reached the bare remote, and all
  commands are in the Command log under "Start feature branch — 7:03 PM".

### Manual checklist
1. ⌃⌘4 → pick "Start feature branch" → change step 2 to `switch -c feature/{name}` in more repos via "Runs in".
2. Type a name in "Preview with {name}" and watch the commands update.
3. ⌘K → type "start" → enter a name → ⌘↩ (preview) → Run; Continue at the pause; Run at the push.
4. ⌃⌥2 runs "Morning update" (fetch, then pull with its plan).
5. Edit a sequence, quit, reopen: it's still there.

### Known issues
- No per-repo streaming output while a long command runs (output appears when it finishes, as in the other plans).
- An all-projects sequence that names specific repos skips the ones a project doesn't have (shown as "Skipped").

## Phase 8 — Menu bar popover ✅ (2026-11-05)

### Built
- `MenuBar/MenuBarPopover.swift`: a `MenuBarExtra` (window style, 360 pt) per board 6. Header with the project, branch,
  submodule count and headline badge (a project menu when several are open); the repo tree with health icon, branch
  (red "detached"), changed-file count and ↑↓ (or "new" without an upstream); Fetch all, Pull all…, Commit & push…
  (commit flow when there are changes, otherwise Push), Open GitFuse; the project's sequences marked "Show in menus";
  "Fetched 10:31 · auto-fetch every 15 min" (or paused / off).
- The icon is a template glyph drawn in code: three staggered bars (synced), + a dot (changes pending), + a triangle
  (attention: detached, conflict, pointer problem, unreadable). Shape only, no color.
- Reads the same `ProjectSession` status the windows use, so it follows FSEvents within the debounce window and adds no
  refresh loop of its own. Actions that need a plan bring the project's window forward and open the plan card there.
- With no project open it lists recent projects with their last-known headline.
- Auto-fetch now skips while Low Power Mode is on, and while a sequence runs.

### Decisions
| Topic | Decision |
|---|---|
| When the icon shows | While GitFuse runs, on by default; switch in Settings (pref `showInMenuBar`) |
| Launch at login | Off; a Settings toggle comes with Phase 9 |
| Which projects | All open projects (front-most first, menu to switch); recents when none is open |
| Background fetch | The existing 15-minute auto-fetch; skipped in Low Power Mode (not on battery in general) |
| Notifications | None for now |
| Sequences | Sequences marked "Show in menus" (one flag for the toolbar menu and the popover) |
| Global shortcut (design's ⌥⌘C) | Not added: it would need a system-wide hotkey; the app's menus have the shortcuts |
| Actions from the popover | Fetch runs in place; Pull / Commit & push / sequences open the window and its plan card (never run unseen) |

### Known issues
- Liquid Glass and the real popover chrome aren't visible in DebugHarness snapshots (`GITFUSE_DEBUG_MENU_BAR=1` hosts the
  popover's content in a plain window).

## Phase 9 — Safety, undo, settings ✅ except the real-repo performance pass (2026-11-05)

### Built
- **Undo points** (`Undo/Undo.swift`, `GitFuse/Undo/UndoSupport.swift`): before commit, pull, merge, rebase,
  cherry-pick, fast-forward, pointer-bump plans and sequence runs, GitFuse records each repo's HEAD/branch and saves
  `refs/gitfuse/snapshots/<time>` (logged under the same action; plan cards say "Undo point first"). Afterwards an
  **Undo toast** (board 7a) offers Undo, with the exact commands under Details; also Project ▸ Undo … (⌥⌘Z). Undo
  re-checks that nothing moved and nothing was pushed, then runs as a plan card: `reset --soft` for commits (changes
  come back staged; the parent's recorded pointers are unstaged), `reset --keep` for merges/pulls (never overwrites
  local edits), back to the old branch or detached HEAD, and `branch -D` (confirmed) for branches the action created.
  Pushing clears the offer; a sequence run that pushed doesn't offer it.
- **Old undo points**: Project Settings shows how many are older than the newest 20 per repo and removes them through a
  plan card (`update-ref -d`, destructive, so confirmed). Never automatic.
- **Settings window** (⌘,): General (appearance, welcome window, menu bar icon, open at login via SMAppService), Git
  (binary, version, choose/default), Sync (auto-fetch on/off, every 5/15/30/60 min), Safety (what's checked).
- **Project Settings** (board 9b; Project ▸ Project Settings… ⌘; or the overview link), stored in
  `~/Library/Application Support/GitFuse/projects/<id>.json`: submodules to **leave alone** (shown with a pause mark;
  skipped by Fetch all, Pull, Push and "all repos" sequence steps, left out of commits by default; nested submodules
  follow their parent), the auto-fetch interval for this project (like the app / off / 5–60 min), and the large-file
  warning limit (1–50 MB; over 100 MB always blocks).
- **Accessibility**: icon-only controls have labels, progress bars speak "N of M done", status is never color-only.
  Keyboard: Space stage, ⌫ discard, ⌘↩ commit/run, ⌘K, ⌃⌘1–4, ⇧⌘F/P/U, ⌥⌘S, ⌥⌘Z, ⌘;.
- The "Everything's in sync" state (board 7b) is the overview when nothing needs attention.
- Test fix: the GitRunner timing tests allow 20 s (their fake commands sleep 30 s), so a loaded full xcodebuild run
  no longer fails them.

### Decisions
| Topic | Decision |
|---|---|
| What gets undo | Commits (incl. cascade), pull, merge, rebase, cherry-pick, ff update, pointer bump, sequence runs' git steps; not push, stash, continue/abort |
| How long | Until you push (or something moves in that repo); the latest action only |
| Snapshot | One ref per repo per action; clean-up is a confirmed plan in Project Settings, keeping the newest 20 |
| Destructive undo steps | `branch -D` of a branch the action created needs the "can't be undone" confirmation |
| Per-project settings | Leave-alone submodules, auto-fetch, large-file limit. Not built: branch policy per submodule and "follow the parent's branch" (the owner's submodules keep independent branches), ignored paths |
| Settings storage | UserDefaults (app) and Application Support JSON (projects); nothing in repos |
| fsmonitor / untrackedCache | Not offered yet: background status runs with `GIT_OPTIONAL_LOCKS=0`, so whether they help must be measured on the real repo first |

### Verified
- Undo tests on fresh fixtures (cascade commit restored exactly, detached fix, pull with a local edit kept, refusal
  after push / later commit, confirmed clean-up of old undo points); project settings tests (nested leave-alone,
  storage, push/pull/sequence skipping). Full suite: 166 tests via `swift test` and the Xcode scheme.
- In the app on fixtures: cascade commit → toast → Undo → both repos back at their old commits, change staged again;
  Settings and Project Settings render; the sample sequence still runs and publishes its branch.

### Manual checklist
1. Commit across repos → the toast appears → Details shows the undo commands → Undo → the commits are gone and the
   changes are staged again.
2. Push → the toast disappears; ⌥⌘Z is disabled.
3. ⌘; → uncheck a submodule → it gets a pause mark; Fetch all / Push skip it.
4. Set this project's auto-fetch to Off; the menu bar popover says "auto-fetch off".
5. ⌘, → Sync → change the interval; Git → shows the git in use.

### Still open
- Performance pass on the real monorepo (needs the owner's path and permission), then decide on fsmonitor/untrackedCache.
- Branch policy per submodule / follow-the-parent switching, ignored paths (only if the owner wants them).
- Phase 10 (Developer ID signing, notarization) needs a paid Developer account.

## After Phase 9 — fixes from daily use (2026-11-06)

### Built
- **Discard All Changes…** (Project menu, ⌥⌘⌫, Changes view only) and a group header right-click "Discard N Changes in
  <repo>…". They act on what the list shows (filter and sidebar selection applied, collapsed groups included), skip
  pointer rows, and go through the usual discard sheet. The sheet says when the list was narrowed ("Only files matching
  “brag-output”…") or pointers were left alone; long command lists scroll instead of being cut at 3 lines. The Trash
  copy runs off the main thread, with a spinner while it runs. The "Filter files" text now lives on `ProjectSession`.
- Stage/unstage (checkboxes, Space, hunks) run one after another (`ProjectSession.enqueueIndexWrite`). Two quick
  clicks used to run two `git add`s at once, and the second failed on `index.lock` (staging ~670 new files took 2.1 s).
  The Changes header shows a spinner when one takes more than 0.3 s.
- Git error alerts shorten the command (240 characters) and git's message (800) and point to the Command log, so a
  command with hundreds of paths can't push the alert off the screen.
- Toolbar branch label: fixed width, shortened in the middle past 28 characters (full name in the tooltip), with
  trailing padding; it used to be clipped by the toolbar capsule.
- Opening a folder from the open panel no longer loops forever in the ownership check (`RepoOpener` walked up an
  `NSURL`, whose parent of `/` is `/..`); this was the "whole app lags" report.

### Known issues
- Stage, unstage and discard pass every path as an argument. Tens of thousands of files at once could exceed the
  argument size limit (about 1 MB); not seen yet.

## Everyday multi-repo flows (2026-11-06)

Asked for after the owner showed their VS Code setup (Source Control per repo, `Subproject commit` diffs, and a team
extension with Submodule Update / Remote Status / Update Remote (All) / Bump Single / Reset / Pub Get, 78 submodules,
`.gitmodules` branches like `release/12_nov_2026`). Goal: the same work in GitFuse without the submodule-manager
feel, every command visible so the owner learns git.

### Built
- **Sync submodules** (`SubmoduleSyncPlanner`, Project menu ⌃⌘J, ⌘K, banner): each submodule to the commit its parent
  uses, on its branch where possible (`SubmoduleMove`): fast-forward the `.gitmodules` branch (else the current one),
  or create it at that commit tracking the remote branch, or switch to a branch already there, else check out the
  commit detached (what `git submodule update` does). Never moves a branch backwards; leaves alone submodules with new
  work the parent doesn't use yet, unpushed commits on a different line, or commits on no branch. Fetches only the
  submodules missing their commit. Detached-but-matching submodules are put back on their branch.
- **Update submodules to latest** (`SubmoduleUpdatePlanner`, ⌃⌘U, ⌘K, banner): fetch the submodules (8 at a time), then
  fast-forward each to `origin/<branch it follows>` and stage the new commits in the parents (ready for "Bump …").
  Leaves alone a submodule on another branch than `.gitmodules` names, or whose branch has local commits.
- **Set up submodules** (`SubmoduleSetupPlanner`): `git submodule update --init --recursive -- <paths>` per parent, from
  the uninitialized banner's new Set Up… button, the menu and ⌘K; then the tree is rebuilt.
- **Pull** now moves submodules with the same `SubmoduleMove` logic. **Actions follow the sidebar selection**: Fetch /
  Pull / Push (toolbar, menu) say "Pull libs/core"; one repository = only that one (`git pull` inside it); Sync / Update
  with a submodule selected act on just it (the old "Bump single submodule").
- **After versions change, run** (Project Settings; default `flutter pub get` when the root has `pubspec.yaml`): the
  last step of Pull / Sync / Update / a sequence's Pull when something moved, with a checkbox to skip it for one run.
  Plan steps can now run a non-git program (`ToolCommand`): no shell, the login shell's PATH, recorded in the Command
  log like git (`GitRunner.executeTool`).
- **Suggestion banner** above the changes list (status only, no extra git): set up → sync (not at the parent's commit,
  or detached with a `.gitmodules` branch) → update (behind their upstream); Not Now hides it until it changes.
- `RepoNode.followBranch` from `.gitmodules` (`Gitmodules.parse`); `CommandExplanation` for merge --ff-only, switch
  --detach, branch --set-upstream-to, submodule update --init…
- **Wording**: GitFuse's own jargon replaced with plain sentences using git's words: "pointer"/"recorded"/"stale
  checkout" → "not in parent yet", "behind parent", "differs from parent", "matches", "N submodules going backwards".
- **Fixed: every git command leaked its pipes** (retain cycles through the termination/readability handlers and the
  timeout timer), ~2 file descriptors per command until launching failed with "Bad file descriptor". With 78
  submodules that happened within minutes (2,600 open pipes). Now ~65 descriptors steady; `ProcessDescriptorTests`.
- `Scripts/make-many-submodules.sh [dir] [count]`: a parent with N submodules shaped like the owner's monorepo.

### Decisions
| Topic | Decision |
|---|---|
| Sync when the parent's commit isn't ahead on the submodule's branch | Check it out (on a branch that has it, created from the remote branch if needed; detached only when no branch fits). Owner expected the submodule's branch to follow the parent's |
| Which branch a submodule follows | `.gitmodules` `branch` (`.` = the parent's branch), else the branch it's on |
| Update | Fast-forward only, stays on the branch (not detached like `git submodule update --remote`), new commits staged in the parent |
| `flutter pub get` | Project setting, last plan step when something moved, skippable per run (q2 A) |
| Scope | Actions follow the sidebar selection (q3); menu bar and the commit sheet's Push… stay project-wide |
| Real-repo speed | The real monorepo is on the work Mac; measured on the 78-submodule fixture instead (q4) |
| Folder of separate repos | Not built (owner: scope is where you run it, i.e. the selection) |

### Verified
- 185 core tests (12 new: Sync on branch / new branch from remote / back on branch, after-update step, Update +
  staging, leaves other branches alone, Set up, tool steps found/missing, Flutter default, pull scope, descriptors).
- In the app on fixtures: the banner on pointer-lab, Sync run (behind + missing fetched, diverged left alone), Update
  run on android-app (design-system fast-forwarded and staged; `flutter pub get` really ran from the login PATH).
- 78 submodules (`make-many-submodules.sh`): open 0.12 s, full status 0.41 s cold / 0.14 s warm, planning Sync 0.13 s,
  planning Update 0.31 s, fetching all 78 local remotes 0.67 s (a real network fetch is latency-bound: ~10× faster
  than one-by-one at 8 in parallel).

### Known issues / next
- Not measured on the real fyers_app (work Mac). Run there: `GITFUSE_BENCH_REPO=<path> swift test --package-path
  Packages/GitFuseCore --filter StatusPerformance` (read-only).
- Switching branches (Branches view) doesn't run Sync or the after-update command yet; the banner suggests Sync.
- No "discard and reset everything" beyond Discard All Changes… (which also copies to the Trash).
- Stage/unstage/discard pass every path as an argument (very large selections could exceed the argument limit).

### Manual checklist
1. `Scripts/make-many-submodules.sh` → open `work/app`: banner "11 submodules aren't on their branch" → Sync… → 11
   `switch release/12_nov` steps → Sync.
2. Fetch all → banner "15 submodules have newer commits" → Update… → each `merge --ff-only origin/release/12_nov`, one
   `git add -- packages/…` in app, `flutter pub get` last (uncheck it) → Update → Changes shows 15 checked submodules.
3. Select packages/pkg_05 in the sidebar: toolbar reads "Fetch pkg_05 / Pull pkg_05 / Push pkg_05…"; Project menu
   "Sync packages/pkg_05…".
4. Project Settings → After versions change: `fvm flutter pub get` → Sync plan shows it last.
5. `work/android-app-uninit` → the overview's Set Up… → plan → Set Up → the sidebar shows the submodules.

## Built-in terminal (2026-11-07)

Owner: "can I run my own terminal inside GitFuse, like VS Code" → chose A (real terminal) + C (Open in Terminal),
approving SwiftTerm.

### Built
- **Terminal tab** in the bottom panel ("Command log | Terminal" switch; ⌃` show/hide, ⌃⇧` new terminal, a Terminal
  button on the collapsed bar). Tabs of the owner's own login shell (`TerminalLaunch`: account shell as `-zsh`, the
  login environment GitFuse resolved, `TERM=xterm-256color`, `TERM_PROGRAM=GitFuse`) started in the sidebar's selected
  repository folder. Shells keep running while the panel shows the Command log or is collapsed; closing a tab or the
  project ends them; an exited shell offers Restart / Close. SF Mono, system colours, follows light/dark.
- **Type into Terminal** (right-click a command in a plan card or the Command log): types it at the prompt of a
  terminal in the folder it runs from (a new one if needed), without pressing Return, so the owner runs it themselves.
- **Open in Terminal / iTerm / Ghostty…** (⌥⌘T, the panel's header): opens the selected repository in the app chosen
  in Settings › General (installed ones only; default Terminal).
- SwiftTerm 1.11.2 via the Xcode project (`XCRemoteSwiftPackageReference`, exact version); `Package.resolved` is in
  `GitFuse.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/`.

### Decisions
| Topic | Decision |
|---|---|
| Terminal engine | SwiftTerm 1.11.2 (1.12+ need the Metal Toolchain, 1.19+ a build plugin needing "Trust & Enable") |
| What runs in it | The owner's commands: no plan cards, not in the Command log (like VS Code); GitFuse sees the effects through FSEvents |
| Shell | Login shell from the account (dscl), started as a login shell in the selected repository |
| Typing commands in | Never presses Return |

### Verified
- In a test copy: the shell starts in the project folder as the login zsh with Flutter on PATH; `git status`, coloured
  `git log --graph` and the prompt render (terminal view rendered to an image; window snapshots don't capture it);
  155×18 cells for the panel size; no shells left after quitting. 187 core tests (TerminalLaunch).

### Known issues
- The window snapshot recorder doesn't capture the terminal's drawing (`GITFUSE_DEBUG_TERMINAL` also writes
  `terminal.png` and the visible text next to the snapshots).
- GitFuse menu shortcuts (⌘K, ⌃⌘…) win over the terminal's own key bindings, as in VS Code.

## Branch popup, commit actions, tags and History filters (2026-11-08)

Owner (Android Studio screenshots): "I need all these functionalities: cherry-pick, revert etc." Answers: q1 A (reset /
undo commit / edit message only for unpushed commits; Revert for pushed ones), q2 B (interactive rebase next round),
q3 A (Check Out a revision defaults to a new branch there).

### Built
- **Commit menu in History** (right-click a commit): Copy Hash / Subject; Cherry-Pick onto the current branch (commits
  not on it; merges with `-m 1`) or Revert Commit (commits on it); Check Out This Commit…; Show Diff with Working Tree;
  Reset <branch> to Here… (sheet: soft / mixed (default) / keep / hard, listing the commits taken off); Undo Commit…
  (`reset --soft HEAD~1`); Edit Commit Message… (`commit --amend --only -m`); Push up to Here… (`push origin
  <hash>:refs/heads/<branch>`); New Branch Here…; New Tag Here…; Save as Patch… (`format-patch -1 -o <folder>`).
  Unpushed commits carry an ↑ mark.
- **Only unpushed commits are rewritten** (`HistoryRewriteCheck`: `rev-list --count base..HEAD` with and without
  `--not --remotes`). Otherwise a sheet explains why, and Undo Commit offers "Revert Instead…".
- **Branch menu** (same items in Branches, History's branch list and the toolbar popup, `BranchMenuItems`): switch,
  check out / update from a remote branch, new branch from it, switch-and-rebase onto the current branch, Compare with
  <current> (commits each side has + file diff), Show Diff with Working Tree, merge, rebase, push / push as new branch,
  update, Rename…, Tracked Branch… (`branch --set-upstream-to` / `--unset-upstream`), Show History, delete (local), and
  delete on the remote (`push --delete`, destructive confirmation).
- **Tags**: listed in Branches, History and the popup (`TagLoader`); check out, new branch from, compare, push
  (`push origin refs/tags/<name>`), delete, delete on the remote; New Tag (lightweight, or annotated with a message,
  optionally pushed in the same plan).
- **Toolbar branch popup** (click the branch name, ⌥⌘B "Branches and Tags…"): search, a repository picker when there
  are submodules (sidebar selection by default), Pull / Push / New Branch / Check Out Tag or Revision / Show History,
  then local, remote and tag rows; each row opens its menu.
- **Check Out Tag or Revision…** (popup, Branches header, Project menu): anything git understands, checked live
  (`rev-parse --verify --end-of-options <x>^{commit}`); "Create a branch there" (default) or "Just look around (detached)".
- **History**: branches/tags list at the left (click to show that branch's history; toggle with the sidebar button),
  filters for Branch / Author (anyone, me, frequent authors) / Date / Path, and a search that asks git (`--grep -i -F`,
  plus a typed hash finds that commit), so it covers commits not loaded yet. Changes list: "Show History of This File".
- **Undo** knows resets: `reset --mixed` is undone with `--mixed`, keep/hard with `--keep`, soft / Undo Commit /
  amend with `--soft` (all verified to restore the exact state in tests).
- Plan-card notes: uncommitted changes, detached HEAD for new commits, and "Submodules stay where they are … use Sync
  Submodules" for actions that change a parent's files. Command explanations for revert, reset modes, tag, amend,
  format-patch, push --delete, branch -m.

### Decisions
| Topic | Decision |
|---|---|
| Rewriting pushed commits | Refused with an explanation; Revert offered (q1 A) |
| Reset default | `--mixed` (nothing lost); `--hard` needs the destructive confirmation |
| Interactive rebase (squash / fixup / drop / reword older / reorder) | Next round (q2 B) |
| Check Out a revision | New branch there by default; detached is the second choice (q3 A) |
| Remote branch / tag deletion | Offered (Android Studio has it), always behind the destructive confirmation |
| Compare | Two-dot file diff (`diff HEAD other`), labelled with its direction; both commit lists |

### Verified
- 199 core tests (12 new in `RefActionTests`: revert/cherry-pick incl. merges, every reset mode, undo commit + edit
  message, the pushed check and marks, push up to, patches, revisions, rename/track/rebase/remote delete, tags,
  History filters, comparisons, undoing resets, classification).
- Test copy on the fixtures: History with the branch list, ↑ marks and filters; the branch popup; Reset sheet; Compare
  sheet; Undo Commit run end to end (commit off, change staged, undo point saved).

### Known issues / next
- Alerts and the popup's glass don't render in window snapshots.

### Manual checklist
1. Click the branch name in the toolbar: search "rel", open release/1.0 › Compare with feature/login.
2. History: right-click your newest unpushed commit › Undo Commit… › Run; the change is staged; Undo (⌥⌘Z) brings it back.
3. Right-click a pushed commit › Reset … to Here… is refused with an explanation; Revert Commit works instead.
4. History › Author › Me; Date › Last 7 days; Path › Choose File…; type part of a message or a hash in the search.
5. Branches: right-click a tag › Push to origin; right-click a local branch › Rename… / Tracked Branch….
6. Check Out Tag or Revision… › `v1.0` › Create a branch there.

## Interactive rebase (2026-11-09)

Owner: "do it" (the round deferred as q2 B): squash, fixup, drop, reorder and editing older messages.

### Built
- **Editor** (`InteractiveRebaseSheet`): the unpushed commits from the chosen one up to HEAD, newest at the top like
  History. Per commit: Keep / Squash ↓ / Fixup ↓ (into the commit below) / Drop; drag or ▲▼ to reorder; the message
  of the selected commit (or of the combined commit, pre-filled with git's combined text) is editable, "Use the
  Original" undoes that. It checks the list (nothing older to squash into, all dropped, empty message) and refuses
  while the repository has uncommitted changes (git would), with a Stash… button.
- **History commit menu** (unpushed commits): Edit Commit Message… (older commits; the latest still uses amend),
  Squash into the Commit Before…, Fixup into the Commit Before…, Drop Commit…, Interactively Rebase from Here….
  Each opens the editor with that change already set up.
- **How it runs** (`InteractiveRebase` in GitFuseCore): one plan step,
  `GIT_EDITOR=true GIT_SEQUENCE_EDITOR='cp <todo file>' git rebase --interactive <base>` (`--root` from the first
  commit). The todo list is shown on the plan card. A new message is applied with
  `exec git commit --amend --only --quiet --cleanup=strip -F <message file>` right after its commit (or its squash
  group). The files live in `~/Library/Caches/com.aswinranjith.GitFuse/rebase/<id>/` (no spaces in the path, so the
  command stays readable); removed when the rebase succeeds, older ones after a week.
- Loading refuses pushed commits (q1 A), merge commits in the range (rebase -i would flatten them), commits not on
  the current branch, and more than 300 commits.
- Undo restores the branch with `reset --keep` (rebase is a HEAD mover). A rebase that stops on a conflict continues
  or aborts through the existing conflict banner.
- Plan cards now show per-command variables (`GIT_EDITOR=true …`) on their own line, so the line is exactly what runs
  (this also applies to Continue rebase / cherry-pick / revert).

### Decisions
| Topic | Decision |
|---|---|
| Feeding git the list | `GIT_SEQUENCE_EDITOR` copying GitFuse's file (the todo is shown); no editor ever opens |
| Rewording | `pick` + `exec git commit --amend --only -F <file>` (a `reword` line would need an editor) |
| Squash message | git's combined message unless edited in the editor |
| Order shown | Newest at the top (like History); the plan card shows git's order (oldest first) |
| Dirty working tree | Refused in the editor with Stash… (no `--autostash`) |
| Merge commits in range | Not offered |

### Verified
- 205 core tests (6 new in `InteractiveRebaseTests`: loading and refusals, squash + fixup + new message in one go
  (same tree, fewer commits), drop, reorder with an older reword, `--root`, problems, undo).
- Test copy on the fixtures: the editor (squash preset), the plan card before running (variables line, todo list),
  and a squash run end to end (two commits became one with both messages; undo point saved; todo files removed).

### Manual checklist
1. History: right-click your newest unpushed commit › Squash into the Commit Before… › edit the combined message ›
   Continue › Run. Then ⌥⌘Z undoes it.
2. Right-click an older unpushed commit › Edit Commit Message… › type › Continue: the plan card shows the
   `exec git commit --amend …` line in the todo list.
3. Interactively Rebase from Here… › drag a commit up, set one to Drop › Continue › Run.
4. With an uncommitted change, the editor's Continue is disabled and offers Stash….
5. Right-click a pushed commit: none of these items appear (Revert Commit is there instead).

## Logo (2026-11-09)

From design board 10 (`docs/design/screens/10-logo.png`): three strands (a parent and its submodules) fuse into one
line that ends in a commit node.

### Built
- **App icon** `GitFuse/AppIcon.icon` (Icon Composer format, written by hand from the board's geometry): Spark
  gradient #2B86F2 → #0A57BE, white strands (outer ones at 70%), white node with a Fuse Blue centre. Dark appearance:
  #1F1F23 background with Night Blue (#5AA6FF) strands and node, as on the board; Clear and Tinted come from macOS.
  Xcode builds the macOS 26+ icon and an `AppIcon.icns` for macOS 15 from it. The empty `AppIcon.appiconset` is gone.
- **In-app mark** (`AppGlyph`: Welcome, first launch, plan cards, project overview) redrawn from the same geometry,
  with the board's thicker strokes at small sizes. `Brand` holds the colours.
- **Wordmark** (`Wordmark`) on the Welcome window: "Git" Semibold + "Fuse" Heavy in Fuse Blue (Night Blue in dark mode).
- **Menu bar glyph**: the board's 16 pt line glyph, with a dot (pending) or a triangle with a cut-out "!" (attention);
  same width in every state.

### Decisions
| Topic | Decision |
|---|---|
| Icon format | Icon Composer `.icon` (macOS 26+ Default / Dark / Clear / Tinted), checked with `ictool` renders |
| Small sizes | Icon Composer can't take per-size art, and Xcode ignores an `.appiconset` next to an `.icon`; the macOS 15 16 px icon is generated (the in-app glyph does use the board's per-size strokes) |
| Accent colour | Unchanged (system accent); the board only defines brand colours for the mark and wordmark |

### Known issues
- The macOS 15 `.icns` at 16 × 16 @1x is soft (generated from the 7.5-unit strokes).

## Prefill commit message: placeholder (2026-11-09)

Owner: "add the action which prefills the commit message; keep the action, we will implement it later."
- **Prefill** button (wand icon) at the top right of the commit box, and Project › Prefill Commit Message. Enabled when
  changes are checked (`canPrefillCommitMessage`).
- Both call `ProjectSession.prefillCommitMessage()` in `GitFuse/Commit/CommitMessagePrefill.swift`, which for now only
  shows "Prefill isn't built yet" under the box for a few seconds (`commitBoxNote`). The file's doc comment lists
  what the real version should do (read-only, through GitRunner, don't overwrite what the owner typed without asking).
- Implemented the same day with Gemini (next section).

## Release DMG (2026-11-09)

- `Scripts/make-release-dmg.sh`: Xcode archive (Release, universal, dSYMs kept in the archive, which shows in the
  Organizer) → export (`mac-application`, the Organizer's Copy App) → compressed DMG with the app, an Applications link
  and the app icon as the disk icon → verify (checksum, mounted app's signature).
- First one: `~/Desktop/GitFuse-0.1.dmg` (7.3 MB), version 0.1 (1).
- Still ad-hoc signed: no signing certificate on this Mac, so it isn't notarized and Gatekeeper asks once on another
  Mac (Open Anyway). Developer ID + notarization are Phase 10.

## Prefill with Gemini (2026-11-09)

Owner: "I have an API key for Gemini; can we integrate the prefill commit message feature."

### Built
- **What's sent** (`PrefillContextLoader`, read-only git logged under "Prefill commit message"): for each repository the
  commit includes (deepest first), `git diff --cached --ignore-submodules=all` (lock and generated files by name only;
  8k characters per file, 60k overall), the submodule commits a parent will record (`git diff HEAD --submodule=log --
  <submodules>`), the branch, and the last 15 commit subjects so the message follows the project's style.
- **Prompt** (`CommitMessagePrompt`): one message for every repository; subject in the imperative, ≤ 72 characters;
  optional short body; follow the recent messages' conventions (ticket keys from the branch name, never invented);
  reply with the message only. The reply is cleaned (fences, quotes, labels).
- **Gemini** (`GeminiClient`, plain URLSession, no SDK): `POST https://generativelanguage.googleapis.com/v1beta/models/
  <model>:generateContent`, key in the `x-goog-api-key` header (never in the URL), `thinkingLevel: low` (retried without
  it for models that don't take it), no temperature (Gemini 3 ignores and will reject it). Errors explained (bad key,
  unknown model, rate limit, network, blocked).
- **Settings › Prefill**: paste the key (saved in the login Keychain, `APIKeyStore`), Check Key (lists the text models
  the key can use), pick the model (default `gemini-3.8-flash`; `gemini-3.5-flash-lite` is the cheaper one), and exactly
  what is sent, with a reminder to check the company's policy for work code.
- **Commit box**: Prefill (Stop while it runs) fills the box; then "Written by Gemini from N files in M repos · What was
  sent · Undo". What was sent shows the instructions, the change text and the reply exactly (the key isn't shown).
  Without a key: "Prefill needs your Gemini API key. Open Settings…".

### Decisions
| Topic | Decision |
|---|---|
| Where the key lives | Login Keychain (an ad-hoc signed update may ask once to allow access) |
| API | generateContent REST (no Google SDK dependency) |
| Default model | `gemini-3.8-flash` (current Flash, GA Sept 2026); chosen in Settings from the key's own model list |
| What the message replaces | Whatever is in the box; Undo puts it back |
| Logging | The git reads are in the Command log; the Gemini request is shown in "What was sent" (not in the Command log, which is for commands) |

### Verified
- 210 core tests (5 new in `PrefillTests`: collecting on the fixtures (staged only, lock file left out, the
  unrecorded submodule commit), shortening, reply clean-up, reply / error / model-list parsing, and a stubbed network
  request: key only in the header, retry without thinking).
- Test copy: Settings › Prefill; Prefill without a key shows the Settings link. A real request needs the owner's key.

### Known issues / next
- Not tried against the live API yet (needs the key).
- A per-project "don't send this project's code" switch, if the company policy needs one.

## Review before pushing (2026-11-09)

Owner: "add an option to see the changes before pushing, as a final confirmation."

### Built
- **Push review** (`PushReviewSheet`, `PushReview` in GitFuseCore): per repository being pushed, where it goes (and
  "new branch"), its outgoing commits, and the files they change on the remote with each file's diff. Read-only:
  `git log <base>..HEAD` and `git diff <base> HEAD`, from the same base the secret / large-file checks scan
  (`@{upstream}`, the commit before a new branch's oldest outgoing commit, or the empty tree; now kept in
  `SyncDraft.Outgoing.base`). Submodule pointer moves appear as "submodule" files.
- **Final confirmation**: with Settings › Safety › "Review the changes before every push" (on by default), the Push
  sheet's button is "Review & Push…" (orange "Review & Push Anyway…" with warnings); the review's own button pushes.
  With it off, "Review Changes…" is still there next to Push.

### Verified
- `SyncTests.reviewsWhatAPushSends` (fixtures, after the login commit: libs/core's two commits and files, the new
  libs/network branch, the parent's file and submodule pointers; all read-only). 211 core tests.
- Test copy: the Push sheet's button and the review (commits, files, diff).

## New branches and ahead/behind, like other git clients (2026-11-09)

Owner (seeing `feat/change ↑0 ↓7` for a branch never pushed): "it should behave exactly as any other git management
system." Checked locally: VS Code's Git extension creates branches with `git checkout -q -b <name> --no-track <ref>`;
Android Studio's New Branch dialog has a "Set tracking branch" checkbox. Plain `git switch -c x origin/main` (what
GitFuse ran) quietly makes x track origin/main, so its ↓ counted main's new commits.

### Changed
- `BranchAction.create(…, track:)`: from a named start point, `--no-track` (VS Code) unless "Track <remote branch>" is
  ticked in New Branch (Android Studio's option, off by default, only shown for a remote start point). The first push
  ("Push as New Branch", `push -u`) then creates and tracks origin/<name>. "Check Out as <name>" from a remote branch
  still tracks it (`--track`), as every client does.
- Ahead/behind shows only what's non-zero (`↑2`, `↓7`), adds the tracked branch when its name differs
  (`↓7 vs origin/main`), and the tooltip says it in words, like `git branch -vv`. In the History branch list, the
  Branches view and the branch popup.
- Memory: match VS Code / Android Studio behaviour (inspect them locally) before choosing git flags.

### Verified
- `NewBranchTrackingTests` (no upstream by default, `--track` when asked, HEAD start without flags, Check Out as still
  tracks). 212 core tests. Test copy: the branch list labels on a fixture branch tracking origin/main.

## Settings alignment and a clearer menu bar popover (2026-11-09)

### Settings
- Every tab is a grouped form like System Settings (`SettingsForm`): labels left, controls right, sections, and
  explanations as section footers that wrap (Safety's undo text was cut off). Prefill's key row: "Saved in Keychain".

### Menu bar popover
Owner: "make the UI interesting with explanations and warnings, not everywhere, but people should understand what is
happening in the background."
- **What needs you** (`MenuBarInsight`): the facts that matter, worst first (unreadable repo, conflicts, a pointer
  going backwards or not pushed, detached HEAD, commits only on this Mac, submodule commits the parent doesn't use yet,
  stale submodule checkouts, new commits on the remote, uncommitted files, submodules not set up), each in plain words
  with a one-line reason and its action (Open, Commit…, Push…, Pull…, Sync…, Set Up…). Three shown, "+N more".
  All clear: "Everything is committed and pushed, as of the fetch at …" (orange note when never fetched).
- **Repo list**: column headings, only the parent and repos with something to report ("N more in sync": the work repo
  has 78 submodules), "–" instead of ↑0 ↓0, "not pushed" for branches the remote doesn't have, tooltips.
- **Buttons say what they'll do**: "Commit 7 files…" / "Push 2 commits…" / disabled "Nothing to commit";
  "Pull 3 new…"; "Fetching…".
- **Background line**: fetching now (download only), last fetch failed (orange, with git's message), or "Fetched 8:20 PM
  · next in 12 min"; a "?" explains what runs in the background (read-only status, download-only fetch, nothing acts
  without a plan card) and the menu bar icon's three states.

## UX review fixes (2026-11-10)

From the honest UX review; the owner said "fix all the what I'd fix items now". Correction: the review said there was
no conflict editor. There was one (per-conflict Yours / Theirs / Both), so item 1 improved it.

### Built
1. **Conflicts** (`ConflictEditorView`): VS Code's Accept Current / Accept Incoming / Accept Both, plus Edit (type the
   merge for a block; `ConflictFile.Choice.custom`), Accept All (current or incoming), and Open in VS Code / Android
   Studio / Xcode / default app / `git mergetool` typed into the Terminal.
2. **Diffs** (`DiffTableView`, `DiffSyntax`): syntax colours by extension (keywords, strings, numbers, comments, tags),
   word-level highlight of the changed part of a replaced line, a Side by Side toggle (remembered, in Changes, History,
   Compare and the push review), and **Stage / Unstage Selected Lines** (select lines in one column;
   `FileDiff.patch(for:selecting:reverse:)` + `git apply --cached --recount`).
3. **Commit box**: Summary (with n/72) and Description, Amend last commit (checks it isn't pushed, loads its message,
   `git commit --amend -m`), and Commit & Push (⇧⌘↩: commits, then opens Push with its checks and review).
4. **Less text**: every 10 pt caption is 11 pt now; the longest explanations shortened; the small sheets' "Next: a plan
   card… nothing runs yet" removed (no longer true for simple actions).
5. **Quick actions** (`QuickActions.swift`): Checkout, Checkout as, Checkout Revision, New Branch (one repository),
   Rename, Tracked Branch and New Tag (not pushed) run straight away, like other clients; a toast shows the exact
   command and Undo (back to the previous branch, rename back, untrack, delete the tag). Clicking is the approval; the
   one-step plan still runs through PlanRunner and the Command log. Settings › Safety › "Show a plan card for simple
   actions too" brings the cards back. Everything else keeps its plan card.
6. **One branch UI**: tabs are Changes / History / Sequences; branches live in History's list and the toolbar popup.
   The drag-and-drop board moved to Project › Branch Board (⌃⌘3), its tutorial behind "?".
7. **Standard names**: Checkout (not Switch to), Checkout and Rebase, Checkout Tag or Revision, Update Submodules (was
   Sync, = `git submodule update`), Update Submodules to Latest Remote (= `--remote`), Initialize Submodules (was Set Up),
   "new commits" (git status's words, not "not in parent yet").
8. **Combined History**: with All repos selected in a project with submodules, one timeline of every repository's
   recent commits, newest first, each with its repository's label; actions and details work per commit's repository;
   Load older commits.
9. **Developer ID**: `Scripts/make-release-dmg.sh` signs with Developer ID, notarizes and staples when `TEAM_ID`,
   `DEVELOPER_ID` and `NOTARY_PROFILE` are set (needs a paid Apple Developer account). Not run.

### Verified
- 213 core tests (new: selected-line staging and unstaging on a real repo; the custom conflict choice). Xcode scheme green.
- Test copies: conflict editor on a real merge conflict; unified and side-by-side diff with syntax colours and word
  highlight; commit box; combined History on the fixtures; a quick Checkout (toast with the command).


## Submodules made simple: what changed, not two hashes (2026-11-10)

The owner found the sidebar confusing (branch, ↑0 ↓0, a change count and one of eight badges on every submodule, plus a
legend drawn over the list), and said the one thing VS Code lacks is seeing *what* changed when a submodule's commit
moves, instead of two hashes. An analysis of VS Code 1.145 and Android Studio 2026.2 (their shipped git code) showed
both show only the two hashes (VS Code: plain `git diff`, "Subproject commit a/b"; Android Studio: a two-pane diff of
the hashes). GitFuse already had the commit list, buried under explanations, with no way to open a commit.

### Built
1. **Sidebar** (`RepoSidebar`): one line per repository: name, branch, ↑/↓ only when non-zero (`AheadBehindLabel
   hidesZero`), change count. Shown only when something is wrong: "⚠ detached" (amber, only when that submodule has
   changes; quiet gray otherwise, since `submodule update` leaves submodules detached), "not initialized", "can't read
   status". Removed: the pointer badges ("matches", "behind parent", …), the root's "N with new commits", and the
   legend (`PointerExplanation.legend` deleted). The status line sits below the list instead of over it.
2. **`PointerMove`** (core, `Repo/PointerMove.swift`): from → to, the commits added and removed (lists capped, counts
   full), and why they can't be listed (not fetched, not initialized). `summary` in plain words: "1 new commit",
   "goes back 1 commit", "2 new, 1 removed", "commit not fetched". Built from status's `PointerReport` (no new git
   calls) or loaded with `rev-parse --verify`, `rev-list --left-right --count`, `log -z --format=`; refuses to run in an
   uninitialized folder (`git -C` would run in the parent).
3. **One view for a moved submodule** (`Shared/PointerMoveView.swift`): header (submodule, summary, `from → to`, what
   to do if a commit is missing: Fetch), the commits (New / No longer included), and the selected commit's files and
   diff (History's `CommitDetailView`). Used by:
   - Changes: the pointer row reads "packages/payments 1 new commit · Retry failed UPI payments once"; its health label
     is gone. Selecting it opens the view (Stage / Unstage, Open).
   - History: a commit's moved submodules are rows that open the view in a sheet. Fixes the count, which stopped at 20.
   - Push review: a submodule shows its commits instead of the "Subproject commit" text.
4. Going backwards stays visible where it matters: red "goes back N commits" with the commits that drop out (Changes,
   History, Push review). Unpushed submodule commits stay a push-time check. Detached commits stay blocked at commit time.
5. Playground: merges dated with their feature (they sorted above everything).

### Verified
- 217 core tests (new: `PointerMoveTests`: wording, both directions on the fixture, missing commit, no git in an
  uninitialized folder). Xcode scheme green.
- Test copies on the playground: payments (1 new commit + its diff), profile (goes back, Stage disabled, red note),
  History sheet for "Bump dependencies" (legacy goes back), push review on packages/legacy, sidebar at 300 pt.

### Tip for VS Code
`git config --global diff.submodule log` makes VS Code's (and git's) submodule diff list the commit messages.

## Gemini where it helps, and checks that don't need it (2026-11-10)

From the review of the earlier AI ideas: build the ones that send no code or don't need AI at all; drop the conflict
helper (a wrong merge hides a bug), "split my changes", plain-English History search and sequences from a sentence.
Rules for every Gemini feature: only on a click, the exact text shown before sending ("What Gemini would get"),
never runs anything itself, and the Keychain is read only when asking (never while drawing).

### Built
1. **"Why did this fail?"** next to every failed command (plan cards, Command log, quick-action toasts):
   `GitFailureCatalog` (core) explains the ~25 most common failures (rejected push, protected branch, login, network,
   `index.lock`, changes in the way, conflicts, divergent branches, detached HEAD, no upstream, missing identity, a
   submodule commit never pushed, `protocol.file`, dubious ownership…) with what to do in GitFuse. Matching git's
   message only picks a help text; nothing depends on it. Unknown messages: "Ask Gemini" with `GitFailurePrompt`
   (the command and git's output only, URL credentials and key patterns masked).
2. **What's New** (`Sync/WhatsNew.swift`): after a fetch, a banner "N new commits on the remote" (Not Now hides it
   until more arrive) and Project › What's New on the Remote…: every repository on a branch behind its upstream, with
   the commits it would get (`IncomingLoader`: `log HEAD..@{upstream}`), each commit's files and diff, Fetch Again and
   Pull All…. **Summarize** asks Gemini for a few bullets from the commit messages and authors only
   (`CommitDigestPrompt`); also on a submodule move that brings 5 or more commits.
3. **Prefill without code**, per project (Project Settings › Gemini, `ProjectSettings.prefillSendsCode`): only the
   staged files' status, names and line counts (`diff --cached --name-status -z` / `--numstat -z`), the branch and
   commit messages. "What was sent" says whether code went.
4. **Push leftovers, no AI** (`LeftoverScanner`): warnings (not blocks) for conflict markers (`<<<<<<< `/`>>>>>>> `
   lines) and debug prints by language (Dart `print(`, Swift `print(`/`debugPrint(`/`dump(`, Kotlin/Java `println(`/
   `System.out.print`/`printStackTrace()`, JS/TS `console.log(`/`debugger`, Python `breakpoint()`/`pdb`), skipping
   tests and comments. TODOs aren't flagged: they're often deliberate. Flutter's `debugPrint` isn't flagged.
5. Tests: fixtures are now built without blocking a thread (`makeFixtures`): 24 tests waiting on the script with
   `waitUntilExit` starved the timing tests' timers in the parallel scheme run (they failed their 20 s bounds now
   and then).

### Verified
- 222 core tests (new: `AssistTests`; Prefill without code and leftover push checks inside the existing Prefill and
  push tests). `swift test` and the Xcode scheme green, the scheme three times in a row.
- Test copies: What's New on the playground (7 commits in 5 repos, a commit's diff), the banner, the push checks, a
  rejected push on scratch fixtures with its "Why did this fail?" popover. Gemini itself wasn't called (it would use
  the owner's key).

### Playground
rebase_lab's "WIP debugging" commit now adds a real `print(` (Push warns about it); teammate_lab and ui_kit show in
What's New.

## Simplification pass: fewer clicks, less on screen (2026-11-11)

Owner: "do a complete review, make it simpler and easy to use, too many clicks; keep the core idea safe; go crazy."
Reviewed every screen on the playground and the fixtures, then changed what got in the way. The core is unchanged:
all git through `GitRunner`, plans for history/remote commands, deepest-first commits, children-first pushes, the
checks, undo points, and every command in the Command log. Branch `simplify-ux`.

### What was complicated
- Opening the playground showed three stacked banners, a second "not initialized" block, the Command log open at
  320 pt and a six-row commit box: **one** row of the changes list was visible in the default window.
- Commit + push took 6 clicks and 4 sheets (Commit… → Run → Push… → Review & Push… → Push → Done), plus ticking boxes.
- Plan cards were mostly text that needs no reading: grids of passed checks, a five-item progress legend, a message
  field per repository, six amber cards on a Pull that only said "left as it is", and "Undo arrives in a later phase".
- One "Project" menu with 35 items in no order.
- Right after a normal commit the project turned red ("4 submodule commits not pushed").

### Changed
| Area | Before | Now |
|---|---|---|
| Banners | Up to three, two lines each | One compact line at a time (`NoticeBanner`): operation in progress → submodule suggestion → what's new |
| Overview | Repeated the uninitialized warning | Only the banner and the checklist line |
| Command log | Open by default | Collapsed by default (its bar shows the last command; ⇧⌘Y) |
| Commit box | Title, Summary + counter, Description (2 lines), Amend checkbox, two buttons, hint | Summary (+ Prefill wand; counter only past 50), Description (1 line, grows), Commit + a ▾ menu (Commit and Push, Amend Last Commit); a hint only when it says something |
| Nothing checked | Commit disabled | **Commit All**: stages what the list shows, then commits (VS Code's smart commit). Pointers that would go backwards and conflicted files are still skipped |
| One repository, nothing to fix | Plan card → Run | Runs straight away; toast with Undo and Push… (Settings › Safety › "Show a plan card for simple actions too" brings the card back) |
| Several repositories, or anything to fix or review | Plan card → Run → Done | Plan card → Run; closes itself on success. A stopped run stays open with Retry |
| After a commit | Sheet's Push… | Toast's Push…, and "Push N Commits…" in the empty changes list |
| Push | Checks → Review & Push… → Push → Done | With every check passed the review opens directly → Push; closes itself, toast "Pushed N repositories". Warnings still stop on the checks sheet first |
| Pull / Update / Initialize | → Done | Close themselves after a clean run (a run that left something alone stays open) |
| Passed checks | A grid of boxes | "✓ N checks passed" (click to list) |
| Pull/Update warnings | A card each | "⚠ N left as they are" (click to list); push warnings keep their cards (they need a decision) |
| Per-repository message | A field in every step | The message is in the command; a pencil opens a field for a different one |
| Menus | Project (35 items) | View (Changes / History / Sequences, Command Log, Terminal), Repository (fetch, pull, push, commit helpers, submodules, project), Branch; projects ⌘1–9 in Window |
| Headline | Red "N submodule commits not pushed" after every commit | Amber "N to push"; red only when nothing is waiting to be pushed yet a commit isn't on its remote |
| Toolbar | Pull all | Pull all ↓N, like Push… ↑N |
| Toasts | Centre, over the commit box | Bottom right |

Code: `NoticeBanner` and `PassedChecks` replace three copies of the banner layout and two of the checks grid;
`ProjectWindow` lost its 165 lines of debug hooks (`ProjectDebugHooks` in `App/DebugHarness.swift`).

### Decisions (made without a question round, as asked)
| Topic | Decision |
|---|---|
| Commit All | Only from the commit box with a summary typed; the menu bar's and ⌘K's Commit still open the card |
| What runs without a card | A commit in exactly one repository whose checks all pass. Cascade commits keep their card |
| Return in Summary | Doesn't commit (⌘↩ does), since a one-repository commit now runs at once |
| Closing by itself | Only clean successes; failures, rejected pushes and runs with warnings stay open |
| Review before push | Kept (the owner asked for it); it is now the first thing shown when the checks pass |

### Verified
- 222 core tests pass (`swift test` and the Xcode scheme, after the last edit).
- Test copies: playground main window (list has room, one banner); a one-repository Commit All on a scratch repo
  (commit made, toast with Undo / Push…); Commit All across the fixture's 5 repositories with the detached fix (every
  parent records its submodules, card closed itself); push of all 5 (remotes equal local HEADs, review opened
  directly, sheets closed, toast); the Pull card on the playground.

### Not verified
- Real clicks: the ▾ menu, ⇧⌘↩ through the hidden button, the pencil, menu bar layout of the new menus, Back from an
  auto-opened review.

### Manual checklist
1. Open the playground: one banner line; the list shows a full screen of rows; the log is a bar at the bottom.
2. Type a summary with nothing checked → "Commit All" → card (several repos) → Run → it closes; toast → Push….
3. In a single repository: type a summary → Commit: no card, toast with the command in the log bar; Undo works.
4. Push with clean checks: the review appears first; Push; a toast says what was pushed.
5. Menus: View, Repository, Branch; ⌘1–9 under Window.

### Ideas not done (ask first)
- One contextual toolbar button (Fetch → Pull ↓N → Push ↑N) instead of three, as GitHub Desktop has.
- Selecting the first change automatically so a diff shows at once.
- The overview's submodule line still uses short labels ("behind parent", "new commits").

## Stashes and shelves, like Android Studio (2026-11-12)

Owner: "implement stash and shelf features; I should be able to see and pop, apply stashes, shelves also like
Android Studio." Stash existed as a sheet (create, and Apply / Pop / Drop by title only); there was no way to see what
a stash holds, and no shelf.

### Built
- **Stashes view** (toolbar tab "Stashes", ⌃⌘5, View › Stashes and Shelves): every repository's stashes and the
  project's shelves on the left; the selected one's files and each file's diff on the right (unified or side by
  side). Stash: Apply… / Pop… / Drop…. Shelf: Unshelve… (bring back, then the shelf goes to the Trash) / Apply and
  Keep… / Delete… (to the Trash) / Show Patch Files in Finder. Same actions on right-click. Follows stashes made in
  the Terminal.
- **Shelf** (`Shelf/Shelf.swift` in GitFuseCore): changes saved as patch files in
  `~/Library/Application Support/GitFuse/shelves/<project>/<id>/` (`1.patch`… + `shelf.json`). One shelf can hold
  any files from several repositories under one name, and it isn't tied to a branch or a repository's stash list.
  git writes and applies every patch:
  - Shelve, per repository: `git add -- <files>` → `git diff --cached --binary --no-renames --output=<patch> -- <files>`
    → `git apply --reverse --index <patch>`. The last step removes exactly what the patch holds and fails as a whole
    otherwise, so nothing outside the shelf can be lost and no destructive command is needed.
  - Unshelve: `git apply <patch>` (working files, not staged, all or nothing). If it doesn't fit, the card offers
    **Merge Instead…** (`git apply --3way`; conflicts are resolved in Changes).
- **Shelve…**: right-click files or a repository's header in Changes, Repository › Shelve Changes… (⇧⌥⌘S, what the
  list shows), or the Stashes view's button. A small sheet asks for the name (pre-filled from the commit box), then the
  plan card shows the commands.
- The Stash sheet (⌥⌘S) now only creates stashes; the list lives in the Stashes view.

### Decisions
| Topic | Decision |
|---|---|
| One tab or two | One "Stashes" tab with both (Android Studio's combined option) |
| Where shelves live | GitFuse's Application Support folder, never in the repo (Android Studio uses `.idea/shelf`) |
| What a shelf can hold | Changed and new files. Not submodule commits, not conflicted files |
| After unshelving | Unshelve removes the shelf (to the Trash); Apply and Keep keeps it |
| Unshelved changes | Not staged (as Android Studio); the 3-way merge stages what merges cleanly (git does) |
| Reading a stash | `git diff <stash>^1 <stash>` + `git show <stash>^3` (new files). **Not** `git stash show --patch`: with `--src-prefix`/`--dst-prefix`, Apple Git 2.54 prints paths with stray bytes in front (seen 11 times in 40 runs) |

### Verified
- 226 core tests (4 new in `ShelfTests`: shelve some files incl. a staged+edited file, a new file, a deleted file with
  a space in its path, while another edit stays; unshelve; refusal onto a changed file and the 3-way merge; a run
  that stops keeps the repositories that finished; a stash's files). Xcode scheme green.
- Test copies on the fixtures: shelved 5 files in 3 repositories and unshelved them (git status identical to before,
  shelf gone); the view with a shelf and a stash; the playground's two stashes with their diffs.

### Not verified
- Real clicks: context menus, the name sheet, Delete's confirmation, Merge Instead….

### Known issues / later
- No "unstash as new branch" (`git stash branch`), no stashing only some files, no shelving single hunks.
- A shelf's repository that no longer exists in the project makes Unshelve stop at that step.

### Manual checklist
1. Changes: select two files → right-click → Shelve 2 Changes… → name → Run. They leave the list.
2. ⌃⌘5: the shelf with its files and diffs → Unshelve… → Run: the files are back, the shelf is gone.
3. Stash… (⌥⌘S) a repository, then in Stashes: look at its files, Apply… (stash stays), Pop… (stash goes).
4. Shelve on one branch, check out another, Unshelve there.

## Pull Requests, through the owner's gh (2026-11-13)

Owner: "can we add a PR section where I can see all PRs associated with this repo?", then "can we add the login there
itself". This reverses part of the old "No GitHub integration" rule; CLAUDE.md's scope decision is reworded.

### Built
- **Pull Requests view** (toolbar tab, ⌃⌘6, View › Pull Requests) for the repository the sidebar selects (the parent
  for All repos): Open / Mine / All; each row shows state, title, number, author, branches, checks and review state.
  The right side shows the description, each check, the commits and the changed files; Open in Browser; right-click
  for Copy Link / Copy Branch Name.
- **Reading** (`PullRequests/PullRequests.swift` in GitFuseCore): `git remote` + `git remote get-url` find
  `owner/name` on github.com, then `gh pr list --repo … --json …` and `gh pr view <n> --repo … --json …`. They run
  through the new `GitRunner.runNetworkTool` (class `network`, no shell, login-shell PATH, `GH_PROMPT_DISABLED=1`),
  when the tab opens, the filter or repository changes, or on Reload. No polling.
- **Checkout…** is a plan of plain git (not `gh pr checkout`): a branch of the repository → `git fetch <remote>
  +refs/heads/<branch>:refs/remotes/<remote>/<branch>`, `git switch -c <branch> --track <remote>/<branch>` (or `switch` + `merge --ff-only` when it exists);
  a fork's → `git fetch <remote> refs/pull/<n>/head:pr/<n>`, `git switch pr/<n>`. On the branch already: "Get New
  Commits…" (fetch + `merge --ff-only`). Nothing is forced.
- **Sign in / install inside GitFuse**: Sign In… runs `gh auth login --hostname github.com --git-protocol ssh
  --skip-ssh-key --web` in the built-in Terminal (one-time code, browser); gh keeps the login in the Keychain and
  the flags keep it from touching git's config or SSH keys. Without gh: Install in Terminal (`brew install gh`), or
  a link to cli.github.com when Homebrew is missing. Both run in a new Terminal tab. Sign Out (the "…" menu) is
  only typed; Return is the owner's. The list looks again (a few times) when GitFuse becomes active.
- `GitRunner.runNetworkTool` only runs what's on `networkToolAllowList` (`gh pr list`, `gh pr view`).

### Decisions
| Topic | Decision |
|---|---|
| How to reach GitHub | The owner's `gh` CLI, read-only. No token, API client or OAuth in GitFuse |
| Which repositories | The selected one (one request), not all 78 at once |
| First version's actions | View, Open in Browser, Checkout. No create / merge / comment |
| Signed out vs. other failures | gh's exit code 4 = signed out; anything else shows gh's message verbatim |
| CI checks | Shown (one icon per PR, each check in the details); a re-run check counts by its newest run |
| Sign Out | In the tab's "…" menu, not in Settings (it needs the project's Terminal) |

### Verified
- 239 core tests (13 new in `PullRequestTests`: remote URL forms, decoding list and details, a stand-in `gh` script
  for ready / missing / signed out / failure / unreadable, the checkout plans' exact commands, and both checkout
  plans run against a local remote incl. following a new push, same-named jobs in two workflows, and `gh pr merge`
  being refused outside a plan). Xcode scheme green. `/code-review` run; its 10 findings fixed.
- A test copy with a stand-in `gh`: the list, badges and details render (dark mode).

### Not verified
- **Real GitHub and real `gh`**: gh isn't installed on this Mac. The `gh auth login` flags, real JSON and the
  Install / Sign In buttons' round trip are from gh's documentation, not from a run.
- Real clicks: the plan card from Checkout…, context menus, the "…" menu.

### Known issues / later
- github.com only: GitHub Enterprise hosts and SSH host aliases (`github-work:owner/repo`) show "Not on GitHub".
- Uses `origin` (or the first remote); a fork workflow whose PRs live on `upstream` isn't handled.
- Merged / closed pull requests can't be checked out; no diff of a PR's files in GitFuse (Open in Browser).
- At the window's minimum width the fifth toolbar tab may push buttons into the overflow menu.

### Manual checklist
1. ⌃⌘6 in a GitHub project. Without gh: Install in Terminal, then Sign In… (code + browser); the list appears.
2. Select a PR: description, checks, commits and files; Open in Browser.
3. Checkout… → the card shows `git fetch` + `git switch`; Run. Then "Get New Commits…" on the same PR.
4. Select a submodule in the sidebar: its own PRs. Command log shows every `gh` line.
