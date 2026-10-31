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
