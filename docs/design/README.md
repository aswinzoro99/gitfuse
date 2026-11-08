# Design reference

- `GitFuse-design.html`: the Claude Design export (updated 2026-11-09 with board 10, the logo). It is a self-unpacking
  bundle; open it in a browser.
- `screens/*.png`: each board rendered at its native size with headless Chrome, so the boards can be read
  without a browser (Claude can read these directly).

The mockups use Inter; the app uses SF Pro / SF Mono. GitHub-specific UI is out of scope (see CLAUDE.md → Scope decisions).

| Screen | Board | Used in phase |
|---|---|---|
| `screens/09d-first-launch.png` | 9d · First launch | 1 (without the GitHub row) |
| `screens/09-welcome-projects.png` | 9 · Welcome — projects home | 1 (without "Clone from GitHub" / GitHub card) |
| `screens/09b-separate-projects.png` | 9b · Separate projects (tabs, switcher, project settings) | 1 (tabs, switcher), 9 (project settings) |
| `screens/05-command-log.png` | 5 · Command log drawer | 1 |
| `screens/01-main-window.png` | 1 · Main window — light / dark | 2 (sidebar), 3 (changes + diff), 4 (commit panel) |
| `screens/07b-all-clean.png` | 7b · All clean | 2 / 9 (empty state) |
| `screens/02-commit-plan.png` | 2 · Commit-across plan | 4 |
| `screens/02b-plan-step-fails.png` | 2b · Plan running — step fails | 4 |
| `screens/03-push-readiness.png` | 3 · Push readiness check | 5 |
| `screens/07c-push-rejected.png` | 7c · Push rejected — suggested fix | 5 |
| `screens/04-branches-drag.png` | 4 · Branches — drag to merge / rebase | 6 |
| `screens/08-sequences-build.png` | 8 · Sequences — build & save | 7 |
| `screens/08b-sequences-run.png` | 8b · Click to run — step by step | 7 |
| `screens/08c-toolbar-menu-cmdk.png` | 8c · Toolbar menu & ⌘K quick run | 7 |
| `screens/06-menu-bar-popover.png` | 6 · Menu bar popover | 8 |
| `screens/07a-undo-toast.png` | 7a · Undo toast | 9 |
| `screens/09c-github-connection.png` | 9c · GitHub connection | Out of scope (only the Settings window's tab layout is a useful reference) |
| `screens/10-logo.png` | 10 · GitFuse logo (app icon, dark / tinted, lockup, 16 pt menu bar glyph, colours) | Logo update (2026-11-09) |
