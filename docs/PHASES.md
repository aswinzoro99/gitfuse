# GitFuse — build phases for Claude Code

## How to use this file

1. The project lives in its own git repo with `CLAUDE.md` at the root, this file at `docs/PHASES.md`,
   `docs/PROGRESS.md` for progress notes, and the design in `docs/design/` (see its README for which board belongs to which phase).
2. Start Claude Code in that folder. Paste **one phase prompt** per session. Start a fresh session for each phase
   (PROGRESS.md carries the memory between phases).
3. Every phase starts with Claude **asking questions, raising concerns and proposing a plan**. Answer, approve,
   then let it build. Don't skip this step; it's where most mistakes get caught.
4. At the end of each phase, run the manual test checklist Claude gives you, then commit.
5. If Claude drifts into a later phase's work, say: "Stop, that belongs to Phase X. Note it in PROGRESS.md."

| Phase | What you get |
|---|---|
| 0 | Configured Xcode project, core package, safe fixture repos |
| 1 | First launch + welcome (projects home) + project tabs + git connection + command log |
| 2 | Repo tree sidebar with live status and pointer health |
| 3 | Flat changes list across all repos + diff viewer + staging + discard |
| 4 | Plan engine + cascade commit (the heart of the app) |
| 5 | Fetch/pull all, push readiness checks, ordered push |
| 5b | History: commit list with graph, commit details and diffs, per repo and across submodules |
| 6 | Branches view with drag-and-drop, plus create / switch / delete branches |
| 6b | Stash, and resolving merge conflicts inside the app |
| 7 | Sequences (saved multi-step recipes) + ⌘K quick run |
| 8 | Menu bar popover |
| 9 | Undo snapshots, settings (app + per project), performance, polish |
| 10 | (Optional, later) Signing, notarization, updates, website |

Out of scope for all phases: GitHub integration (accounts, API, PRs, CI, branch rules). See CLAUDE.md → Scope decisions.

---

## Phase 0 — Foundations

```
We're starting Phase 0 of GitFuse. Read CLAUDE.md first.

Goal: an empty but correctly configured native macOS app, a testable core package, and fixture repos so we never test on my real repositories.

Before writing any code:
1. Ask me the questions below (plus any others you think matter), grouped, with your recommendation for each.
2. List design or technical concerns you see in CLAUDE.md's plan.
3. Propose the project structure (folders, targets, packages) and wait for my approval.

Questions to ask me:
- Which macOS and Xcode versions do I have? Minimum macOS target?
- App name and bundle identifier?
- Swift 6 strict concurrency from the start, or Swift 5 language mode to move faster?
- Which git is installed and where (Apple's /usr/bin/git or Homebrew)? Version?
- Do my real repos use git-lfs, commit hooks (husky, pre-commit…), or commit signing (GPG/SSH)?
- Do I have an Apple Developer account yet (decides whether we set up signing now or later)?

Build:
- Xcode project: macOS app target (SwiftUI lifecycle), App Sandbox OFF, Hardened Runtime ON.
- Local Swift package GitFuseCore (no UI imports) with a test target; the app depends on it.
- Scripts/make-fixtures.sh: idempotently creates, in a temp directory, bare remotes plus a working clone of "android-app" matching the fixture shape in CLAUDE.md (including the detached HEAD in libs/network, nested libs/design-system/icons, and the uncommitted changes). Prints the fixture path.
- .gitignore for Xcode/Swift.
- docs/PROGRESS.md with a Phase 0 entry.

Out of scope: any git features or UI beyond an empty window.

Done when:
- The app builds and launches showing an empty window.
- Core package tests run and pass (a placeholder test is fine).
- make-fixtures.sh works; show me the output of `git submodule status --recursive` inside the fixture.
- PROGRESS.md updated, manual test checklist given, changes committed.
```

---

## Phase 1 — First launch, welcome, project tabs + git connection

```
Phase 1 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: the app's first-launch setup, the welcome (projects home) window, project windows as native tabs, and a solid git connection layer — GitRunner and the command log — that every later feature builds on.

Design: docs/design/screens/09d-first-launch.png, 09-welcome-projects.png, 09b-separate-projects.png (tabs + project switcher only), 05-command-log.png. Leave out every GitHub element in them.

Before coding: ask me the questions below plus any others, list your concerns, propose a plan (types, files, tests), and wait for my approval.

Questions:
- The boards define first launch (9d) and the projects home (9). Confirm, or tell me what to change. What replaces the GitHub row in first-launch checks (e.g. nothing, or "git-lfs installed" if my repos need it)?
- Projects open as native window tabs with a toolbar project switcher (board 9b). Confirm, and should "Open in new window" also exist?
- Include "Clone from URL" now (plain git, --recurse-submodules by default) or later?
- If a repo has uninitialized submodules: offer to initialize them (as a plan), or only show a warning?
- How many recent projects to remember? Remove missing paths automatically or mark them?
- What minimum git version should we require? (Propose one and justify it, e.g. features we'll need later like merge-tree --write-tree.)

Build — GitFuseCore:
- GitLocator: find the git binary (configurable path), read `git --version`, enforce the minimum version, resolve the login-shell environment so PATH, hooks, and git-lfs work when launched from Finder.
- GitRunner (actor): runs argv via Process in a working directory with timeout and cancellation; captures stdout, stderr, exit code, duration; supports streaming output; sets GIT_TERMINAL_PROMPT=0; sets GIT_OPTIONAL_LOCKS=0 for readOnly commands. Every run creates a CommandRecord.
- Command classification (readOnly / indexOnly / historyOrRemote) with a guard that refuses historyOrRemote commands unless they come from an approved Plan (just the types and guard for now).
- CommandLog: in-memory store + persistence (JSON lines in Application Support, per project), grouped by user action; background actions flagged so the UI can hide them.
- ShellQuoting: render argv as an exact, copy-pasteable command line.
- RepoOpener: validate a folder (`rev-parse --show-toplevel`), detect if it's inside a submodule (`--show-superproject-working-tree`) and offer to open the superproject instead, count submodules (including nested), detect uninitialized ones.
- Environment checks for first launch (read-only): git found + version + path, commit identity (user.name/user.email), SSH key / ssh-agent presence.

Build — UI:
- First-launch window (9d): setup checks, "Open a repository…", drop zone, preferences (appearance; "show in menu bar" and "auto-fetch" are stored only — their behaviour comes in later phases), "Skip for now".
- Welcome / projects home (9): open folder (NSOpenPanel), drag a folder onto the window, recent projects (name, path, current branch, submodule count, last opened), filter, "Show this window when GitFuse opens". Status badges like "6 to push" arrive in Phase 2.
- Project window shell as a native tab, with toolbar project switcher (⌘1–⌘9), an empty main area for now, and the Command log drawer at the bottom: chronological entries grouped by action, exit-status icon, duration, expandable output, "Copy command", "Copy as script", repo filter chips, search.
- Friendly error states: git not found, git too old, not a repository, permission denied.

Tests: GitRunner on fixtures (success, non-zero exit, timeout, cancellation), quoting edge cases (spaces, quotes, unicode paths), RepoOpener cases (normal repo, path inside a submodule, not a repo, uninitialized submodules).

Done when: I can open the fixture android-app by picker and by drag, it appears in recents after relaunch, two projects open as tabs, and every command the app ran is visible in the log exactly as I'd type it in Terminal. Give me a manual test checklist, update PROGRESS.md, commit.
```

---

## Phase 2 — Repo tree + live status

```
Phase 2 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: the left sidebar repo tree — parent at the root, submodules nested (recursively) — with live, accurate status and pointer health for every repo.

Design: docs/design/screens/01-main-window.png (sidebar, pointer-health legend), 07b-all-clean.png (empty state).

Before coding: ask me the questions below plus any others, list concerns (especially performance on a large monorepo), propose a plan, and wait for approval.

Questions:
- Refresh strategy: FSEvents with what debounce interval? Also refresh when the app regains focus?
- Show untracked files by default? How to handle huge untracked or ignored folders (build outputs, node_modules)?
- May you run read-only commands on my real monorepo to measure performance? (I'll give the path if yes.)
- Sidebar row density: which badges are essential (branch, dirty count, ahead/behind, pointer health) and which go in a tooltip?
- How should "pointer health = unknown" (remote data not fetched) be shown?

Build — GitFuseCore:
- RepoGraph: build the submodule tree recursively (from .gitmodules + `ls-files --stage` gitlinks), including nested submodules and uninitialized ones.
- RepoStatus per repo from `status --porcelain=v2 --branch -z`: branch or detached, upstream, ahead/behind, counts of staged/unstaged/untracked/conflicted.
- PointerHealth per submodule using the states in CLAUDE.md: compare the recorded pointer (parent) with the submodule HEAD; check whether the recorded commit exists on the submodule's remote-tracking refs; return `unknown` when data is missing instead of guessing.
- Parallel status collection with a concurrency limit; FSEvents watcher with debounce; cancellation of stale refreshes.

Build — UI:
- Sidebar tree matching the design mockups: name, branch (or a "detached" warning badge), dirty count, ahead/behind arrows, pointer-health indicator (icon + color + tooltip explaining it in plain English). "All repos" row at the top.
- Main area placeholder showing the selected repo's summary; "Everything's in sync" empty state (7b).
- Status badges on the welcome window's recent projects.

Tests: fixtures covering every pointer-health state, nested submodules, detached HEAD, uninitialized submodule, ahead/behind.

Done when: the fixture tree shows correct states, editing a file in Finder/editor updates the sidebar within the debounce window, and the UI stays responsive during refresh. Report timings if I allowed testing on my real repo. Manual checklist, PROGRESS.md, commit.
```

---

## Phase 3 — Flat changes list + diffs + staging

```
Phase 3 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: one flat list of all changed files across the parent and every submodule, grouped by repo, with a fast diff viewer and staging.

Design: docs/design/screens/01-main-window.png (changes list, diff pane, hunk checkboxes, keyboard hints).

Before coding: ask me the questions below plus any others, list concerns, propose a plan, and wait for approval.

Questions:
- Staging granularity in this phase: files only, or hunks too? (The design shows hunk checkboxes; hunk staging is more work; recommend an order.)
- Diff style: unified, side-by-side, or a toggle (the design shows a Unified/Split toggle)? Show whitespace changes?
- Max diff size before we truncate or show "large diff — load anyway"?
- Binary files, renames, permission changes: how much detail?
- Keyboard shortcuts for stage/unstage/next file (design: Space stage file, H stage hunk, ⌘J/⌘K next/prev file — note ⌘K conflicts with the Phase 7 quick-run palette)?

Build — GitFuseCore:
- Aggregated change model across all repos, grouped by repo, filterable by sidebar selection.
- Diff loading with `diff -z --no-color` (staged and unstaged), parsed into files/hunks/lines; renames and binary detection.
- Parent pointer changes rendered as commit summaries, not hashes, using `diff --submodule=log` (e.g. "libs/core: +2 commits — Add token refresh, Fix null session"). Handle pointers moving backwards visibly.
- Staging/unstaging (indexOnly class): `add -- <path>` / `restore --staged -- <path>`, hunks via `apply --cached` if agreed. Always logged.
- Discard changes (added 2026-11-01): a confirmed, logged plan per file selection; the discarded version goes to the Trash first.

Build — UI:
- Center list with collapsible repo sections (repo name + branch), checkboxes, file status icons, filter field.
- Diff pane that stays fast on large files (use an AppKit text view if SwiftUI is too slow — explain your choice).
- Pointer-change rows styled distinctly, clickable to expand the commit list.

Tests: diff parser cases (adds, deletes, renames, binary, no newline at end, unicode), pointer summaries including backwards movement, staging round-trips on fixtures.

Done when: I can see all fixture changes in one list, stage/unstage across repos, read pointer changes as commit summaries, and large diffs don't freeze the UI. Manual checklist, PROGRESS.md, commit.
```

---

## Phase 4 — Plan engine + cascade commit (core feature)

```
Phase 4 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: the Plan → Run → Log engine and the cascade commit: one commit flow that commits each selected submodule deepest-first, then commits the parent with the updated pointers, showing every command before it runs.

Design: docs/design/screens/01-main-window.png (commit panel on the right), 02-commit-plan.png, 02b-plan-step-fails.png.

Before coding: ask me the questions below plus any others, list concerns (especially failure handling halfway through), propose a plan, and wait for approval.

Questions:
- When I start a feature, do I create the same branch name in every submodule I touch, or do submodules usually stay on main/detached while only the parent gets the feature branch? (This decides the default pre-flight fix.)
- If a submodule is on a detached HEAD, default fix: create a branch named after the parent's branch, switch to an existing branch, or ask every time?
- Commit messages: one shared message for all repos, or one intent + per-repo messages? Should the parent message list the child commits (e.g. as trailers with short hashes)?
- Commit hooks and signing: run hooks normally (recommended)? Is commit signing in use?
- If step 3 of 5 fails, what should the UI offer: retry, skip, or stop and explain (recommended: stop and explain, never auto-continue)?

Build — GitFuseCore:
- Plan model: ordered steps (repo, argv list, plain-English explanation, per-flag explanations, risk level), status per step.
- PlanRunner: executes steps in order through GitRunner, streams progress, stops on first failure, records everything under one CommandLog action. Only path allowed to run historyOrRemote commands.
- CascadeCommitPlanner: computes deepest-first order from RepoGraph, includes only repos the user selected, adds the parent step that stages updated gitlinks plus selected parent files (and intermediate "pointer only" commits, e.g. libs/design-system bumping icons).
- Pre-flight checks: detached HEAD, branch mismatch with the parent, nothing staged, merge/rebase in progress, unresolved conflicts, parent code staged while a changed submodule is excluded (warn), submodule pointer would move backwards (block).

Build — UI:
- Commit panel per the design: one intent field, list of repos that will receive commits with editable messages and include/exclude toggles, primary button "Commit across N repos…".
- Plan card sheet: pre-flight warnings with one-click fixes (each fix is itself shown as commands), ordered steps with commands in SF Mono, flag tooltips, "Copy as script", Run; live per-step status (pending/running/done/failed); inline error output on failure with a clear explanation of the repo state afterwards.

Tests: end-to-end on fixtures — commit across 4 repos and verify the parent records the new pointers in the right order; detached HEAD fix path; a failing hook mid-plan stops later steps and leaves a clearly reported state; backwards-pointer is blocked.

Done when: I can commit the fixture login feature across libs/network, libs/core, libs/design-system/icons and the parent in one flow, see every command before running, and the result matches what I'd get doing it by hand. Manual checklist, PROGRESS.md, commit.
```

---

## Phase 5 — Sync: fetch, pull, push readiness, ordered push

```
Phase 5 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: safe syncing across the whole repo tree: Fetch all, Pull all (recursive), a push readiness check, and pushing children-first, parent-last.

Design: docs/design/screens/03-push-readiness.png, 07c-push-rejected.png.

Before coding: ask me the questions below plus any others, list concerns, propose a plan, and wait for approval.

Questions:
- Default pull strategy: fast-forward only (recommended), merge, or rebase?
- After pulling the parent, update submodules to the recorded pointers? What if a submodule has local commits or changes (recommend: warn and skip that submodule, never discard)?
- New branches without upstream: set upstream automatically on first push?
- Readiness checks: which secret patterns to scan for, and what large-file threshold?
- When warnings exist (amber, not red), allow "Push anyway"?

Build — GitFuseCore:
- Fetch all: parallel per repo with a concurrency limit, progress per repo, refreshes pointer health afterwards.
- Pull all: a Plan (parent first, then submodule updates per the agreed rules); never discards local work.
- PushReadiness: unpushed submodule commits referenced by the parent (will be pushed first), pointer moved backwards compared with the remote parent (merge-base --is-ancestor), detached HEADs, uncommitted leftovers, secret patterns in outgoing diffs, large files in outgoing commits. Each result: pass / warn / fail + plain-English explanation + suggested fix plan.
- PushPlanner: children first (deepest first), parent last (with `--recurse-submodules=check`), stop on first failure. Rejected push (non-fast-forward): explain and propose a fix plan (fetch + rebase/merge per my default).

Build — UI:
- Push readiness sheet per the design: checklist, "what will leave this machine" summary per repo, explicit push order with commands, buttons Fix issues / Push anyway (only without red) / Cancel.
- Push-rejected sheet with incoming commits, conflict prediction and a suggested fix plan.
- Toolbar Fetch all / Pull all / Push… wired up with progress.

Tests: fixture remotes for rejected push, backwards pointer, unpushed submodule commit, secret pattern detection, pull with a dirty submodule.

Done when: pushing the fixture feature pushes submodules before the parent, a rejected push is explained with a fix, and nothing ever discards local work. Manual checklist, PROGRESS.md, commit.
```

---

## Phase 5b — History

```
Phase 5b of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: the history every git client has: a commit list with a branch graph, commit details and their diffs, for the
selected repo, with submodule pointer moves shown as commit summaries.

Before coding: ask me the questions below plus any others, list concerns (especially performance on long histories),
propose a plan, and wait for approval.

Questions:
- Default scope: current branch only, or all branches (graph)?
- How far back to load (paging size), and search (message, author, hash, path)?
- Across submodules: show the parent's history with pointer bumps expanded inline, or switch repos from the sidebar?
- Actions from history in this phase (copy hash, checkout as detached is historyOrRemote → plan), or read-only for now?

Build — GitFuseCore:
- History loading with `log --format=` + `%x00`/`%x1f` separators and `-z`, paged; graph lanes computed from parents.
- Commit details: `show --format=` header + the same diff parser as Phase 3; pointer bumps as commit summaries.

Build — UI:
- History tab next to Changes: commit list (graph, subject, author, relative date, refs as chips), commit details pane
  reusing the diff viewer.

Tests: graph lanes (merges, octopus, branch tips), paging, pointer-bump summaries.

Done when: I can browse android-app's and each submodule's history, read any commit's diff, and long histories stay fast.
Manual checklist, PROGRESS.md, commit.
```

---

## Phase 6 — Branches view + drag-and-drop

```
Phase 6 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: a branches view where drag-and-drop (or click-source-then-target) performs merge, rebase, push, update, cherry-pick and submodule bumps — always through a plan card. Also create, switch (checkout) and delete branches, across the parent and submodules where it makes sense (added 2026-11-01).

Design: docs/design/screens/04-branches-drag.png.

Before coding: ask me the questions below plus any others, list concerns (especially rebase across submodules and conflict handling), propose a plan, and wait for approval.

Questions:
- Layout: branch lanes or cards (the design shows cards, local and remote side by side)?
- Which drops are in v1? Proposed: branch→branch (merge/rebase), local→remote (push), remote→local (update), commit→branch (cherry-pick), submodule→"latest on remote" (bump).
- Merge default: --no-ff or fast-forward when possible?
- "Apply across parent + submodules" toggle: only repos that have a same-named branch?
- Conflicts: in this phase, show state + abort plan + "open in external merge tool", with a full conflict UI later — OK?

Build — GitFuseCore:
- Branch and commit listing via for-each-ref and log with machine formats.
- Drop intent → Plan mapping for each agreed gesture.
- Hover preview: fast-forward detection via merge-base; conflict prediction via `merge-tree --write-tree` without touching the working tree; result: Fast-forward / Clean merge / N conflicts predicted.

Build — UI:
- Branches view matching the design, drag sources and drop targets with live preview badges, drop menu (Merge / Rebase / Fast-forward), two-click mode with a hint, every action opening the plan card.
- Conflict state banner with abort plan and external tool option.

Tests: preview correctness on fixtures (ff, clean, conflicting), each gesture produces the expected plan, abort leaves repos clean.

Done when: dragging feature/login onto main in the fixture shows an accurate preview and a correct plan, and every gesture has a click alternative. Manual checklist, PROGRESS.md, commit.
```

---

## Phase 6b — Stash and conflicts

```
Phase 6b of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: stash (save, list, apply, drop) across the parent and submodules, and resolving merge/rebase conflicts inside the
app (ours / theirs / both per hunk, mark resolved, continue or abort), always through plans.

Before coding: ask me the questions below plus any others, list concerns, propose a plan, and wait for approval.

Questions:
- Stash across repos: one "stash everything" that stashes each dirty repo (with a shared message), or per repo only?
- Include untracked files in stashes by default?
- Conflict editor: three-way (base / ours / theirs) or two-way with conflict markers highlighted?
- External merge tool support (opendiff/FileMerge, Kaleidoscope…) as an alternative?

Build — GitFuseCore: stash list via `stash list --format=` (machine format); conflict state from `status --porcelain=v2`
(`u` entries) and `ls-files -u -z` stages; resolution writes the file and stages it.

Build — UI: Stash sheet/list; conflict banner + editor; continue/abort as plans with visible commands.

Tests: stash round-trips across submodules, conflict resolution on fixtures (merge and rebase), abort leaves repos clean.

Done when: I can stash and restore work across repos, and resolve a conflicting merge in the fixture without a terminal.
Manual checklist, PROGRESS.md, commit.
```

---

## Phase 7 — Sequences + ⌘K quick run

```
Phase 7 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: saved, reusable multi-step recipes ("Start feature branch", "Sync with develop", "Morning update") that run across chosen repos step by step through the Plan engine, plus a ⌘K palette to find and run any action or sequence.

Design: docs/design/screens/08-sequences-build.png, 08b-sequences-run.png, 08c-toolbar-menu-cmdk.png.

Before coding: ask me the questions below plus any others, list concerns (especially free-form git steps vs. the command-class rules), propose a plan, and wait for approval.

Questions:
- Storage: per-project JSON in Application Support plus "All projects" sequences (as in the design)? Export/import as a file?
- Variables: text variables like {name} plus built-ins {repo} {branch} {date}? Validate values (e.g. git branch-name rules)?
- Step types in v1: Git command, GitFuse action (Fetch all, Pull all, Commit across…, Push…), Pause & confirm. Free-form git subcommands, or an allowlist?
- Steps that change history or remotes: approve the whole sequence once from its dry run, or always stop for a plan card at those steps (the design marks push as "Always asks")?
- Shortcuts like ⌃⌥1: app-only, or system-wide?
- "Record from command log" and "Save last action as sequence…": v1 or later?

Build — GitFuseCore:
- Sequence model (Codable): steps, per-step repo targets (respecting deepest-first / parent-last), "if it fails" policy, variables.
- Variable substitution with validation and correct quoting.
- Dry run: expands a sequence into the exact commands per repo (the "What will run" preview).
- SequenceRunner on top of PlanRunner: one step at a time, pause steps, skip step, stop, pause-after-each-step, stop on failure; push steps trigger the push readiness check; undo snapshot before the first history-changing step; everything logged under one action ("Start feature branch — 10:12").

Build — UI:
- Sequences tab (list + editor + "What will run" preview) per board 8; drag to reorder steps; Duplicate / Dry run / Save.
- Run view per board 8b: progress bar, per-repo streaming output, controls, recent runs.
- Sidebar Sequences section, toolbar Sequences menu, and ⌘K palette per board 8c (fuzzy search over actions and sequences, inline variable fields, ↩ run, ⌘↩ preview commands first).

Tests: variable substitution and quoting, dry-run output, ordering across repos, run stops on failure, pause/resume/skip, push step goes through readiness.

Done when: I can build "Start feature branch" from the design on the fixtures, dry run it, run it from ⌘K with {name}=signup-flow, and every command appears in the log grouped under the run. Manual checklist, PROGRESS.md, commit.
```

---

## Phase 8 — Menu bar popover

```
Phase 8 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: a macOS menu bar extra with a compact popover showing repo-tree health and quick actions.

Design: docs/design/screens/06-menu-bar-popover.png.

Before coding: ask me the questions below plus any others, list concerns (background work, battery, multiple open repos), propose a plan, and wait for approval.

Questions:
- Menu bar icon always present, or only while the app runs? Launch at login?
- Which projects appear: the last opened, pinned projects, or all open tabs?
- Background fetch: off, or every N minutes (design: 15)? Pause on battery / low power mode?
- Notifications (e.g. "parent records an unpushed submodule commit")? Or none?
- Show sequences marked "Menu bar" in the popover?

Build:
- MenuBarExtra with a window-style popover (~360pt wide) per the design: parent + submodules with branch, dirty count, ahead/behind, health indicator; quick actions Fetch all, Pull all, "Commit & push…" (opens the main window at the plan card), Open GitFuse.
- Menu bar icon states as template glyphs: synced / changes pending / attention needed (shape, not color).
- Shares the same core state as the main window (no duplicate refresh loops).
- Launch at login via SMAppService if agreed.

Done when: the popover reflects changes within the debounce window, quick actions route through plans, and background work respects the agreed limits. Manual checklist, PROGRESS.md, commit.
```

---

## Phase 9 — Safety, undo, settings, performance, polish

```
Phase 9 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: make it safe and pleasant for daily use: undo snapshots, settings (app-wide and per project), performance on my real monorepo, accessibility, and all empty/error states.

Design: docs/design/screens/07a-undo-toast.png, 09b-separate-projects.png (Project settings panel), 07b-all-clean.png, 09c-github-connection.png (Settings window tab layout only; no Accounts tab).

Before coding: ask me the questions below plus any others, list concerns, propose a plan, and wait for approval.

Questions:
- Undo guarantees: which actions get an undo (commit, merge, rebase, cherry-pick, pull)? How long are snapshots kept?
- Snapshot mechanism: propose one (e.g. refs under refs/gitfuse/snapshots/ per repo, plus a stash for dirty state) and explain trade-offs and what undo can NOT restore (e.g. already-pushed commits).
- Undo plans can contain destructive steps (e.g. `branch -D` of a branch the plan created): confirm how those are presented.
- Settings window tabs: General, Projects, Sequences, Safety. App-wide: git path, fetch interval, secret patterns, large-file threshold, default pull strategy — anything else?
- Per-project settings (board 9b): which submodules are included, branch policy per submodule (follow parent / stay on main), what submodules do when the parent switches branch (Follow / Ask each time / Stay put), auto-fetch schedule, ignored paths and large-file limit. Confirm the list.
- Performance: may we suggest enabling core.fsmonitor and core.untrackedCache on my repo (shown as a plan, never automatic)?

Build:
- Undo snapshots taken automatically before history-changing plans; "Undo" toast after success; undo itself is a plan with visible commands.
- Settings window and per-project settings (stored in Application Support, never in the repo).
- Performance pass on my real repo (read-only, with permission): measure, then fix the slowest paths; offer fsmonitor/untrackedCache as a plan.
- Accessibility: VoiceOver labels, no color-only signals, full keyboard navigation.
- Empty states (all clean and in sync), error states (push rejected, git missing, repo moved), consistent with the design.

Done when: I can use GitFuse for a full day on my real monorepo without dropping to the terminal for the core workflow. Manual checklist, PROGRESS.md, commit.
```

---

## Phase 10 — Share it (optional, when you decide to release)

```
Phase 10 of GitFuse. Read CLAUDE.md and docs/PROGRESS.md first.

Goal: prepare GitFuse for other people: signing, notarization, distribution, updates, and a simple website.

Before coding: ask me the questions below plus any others, list concerns, propose a plan, and wait for approval.

Questions:
- Is my Apple Developer account active, and what's the Team ID?
- Free or paid at launch? If paid: Paddle or Lemon Squeezy, and offline license-key verification?
- Domain name and website content (hero, screenshots, download button, privacy statement)?
- Any analytics or crash reporting? (Default: none, or privacy-friendly and opt-in.)

Build:
- Developer ID signing + notarization + stapling, scripted (make release).
- DMG packaging.
- Sparkle auto-updates with a static appcast hosted on the website (Sparkle is a third-party dependency — confirm first).
- A simple static landing website (download, screenshots, changelog), deployable to free static hosting.
- Release checklist in docs/RELEASE.md.

Done when: a fresh Mac can download the DMG from the website, open the app without Gatekeeper warnings, and receive an update. PROGRESS.md, commit.
```
