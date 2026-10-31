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
