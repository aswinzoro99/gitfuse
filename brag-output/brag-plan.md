# GitFuse — brag plan

## What it is
A native macOS Git client for one repo with many (nested) submodules: you write one "What did you change?",
it commits every submodule deepest-first, then the parent, and pushes children before the parent. Every git command
is shown on a plan card before it runs.

- **For:** developers living in a monorepo full of submodules (the owner's Flutter monorepo).
- **Sets it apart:** treats one logical change across many repos as one flow; refuses the classic submodule
  mistakes (detached HEAD commits, parent pushed too early, pointer moved backwards); nothing is hidden.
- **Most impressive claim:** "Commit across 5 repos" → 11 git commands, in the right order, shown before they run.
- **Visual hook:** a terminal full of `git -C …` commands ending in the teammate's classic
  `did not contain c16240b` error.
- **Real UI shown:** sidebar with pointer health, the flat changes list + commit box, the commit plan sheet with the
  detached-HEAD pre-flight card and run, the "Ready to push?" push order.
- **Tone:** `default` leaning `app-store`: punchy hook, then clean native-Mac calm.
- **Share caption:** "1 feature, 5 repos, 11 git commands. GitFuse turns a submodule-heavy commit into one plan you
  can read before it runs."

## Source material & honesty notes
- The app is SwiftUI, so it can't be imported into a browser. Its UI is rebuilt in HTML from the design boards
  (`docs/design/screens/01, 02, 03`) and the strings in the Swift source (`WelcomeWindow.swift`, `CommitPlanSheet.swift`,
  `SyncSheet.swift`), set in SF Pro / SF Mono like the app. The glyph is `AppGlyph` from `Shared/Components.swift`.
- All repo names, branches, messages and hashes are the fictional fixture data (`android-app`, `libs/core`,
  `feature/login`, `a1b2c3d`…). Commit hashes after the run are from the Phase 4 fixture run in PROGRESS.md; the
  parent's hash is illustrative. No real repo, user, path or host appears.
- Out of scope per CLAUDE.md and left out: GitHub connection, PRs, CI.
- "Coming soon" in the outro reflects CLAUDE.md ("public release comes later"). Change it if that's wrong.

## Angle
The pain is the order. Open on the 11 commands it takes to ship one feature across submodules and the one way it
always goes wrong, then show GitFuse doing the whole thing as one readable plan.

## Format & music
1920×1080, 30 fps, 22 s. Music written for the video at **120 BPM** (beat = 0.5 s, bar = 2 s), key **D major**.
Hook = tense pulse on D with ticking hats, a sub hit at the error and a riser; the groove drops on the bar-3 downbeat
(4.0 s): D – Bm – G – A – D – Bm – A, final D chord at 18.0 s ringing out. Every cut below is on a beat.

## Storyboard

| # | Time | Beats | Scene | On screen | Sound |
|---|---|---|---|---|---|
| 1 | 0.0–4.0 | 8 | **Hook** (dark) | Headline builds on beats: "1 feature." (0.0) "5 repos." (0.5) "11 git commands." (1.0). Terminal on the right types the real cascade (`git -C libs/design-system/icons commit…` → `git push origin feature/login`). At 2.0 red output: `fatal: … did not contain c16240b` and the headline adds "1 wrong order." in red. 3.75 circular light wipe. | Filtered D pulse, soft ticks, keyclicks under it; sub hit + low sting at 2.0; riser into 4.0 |
| 2 | 4.0–7.0 | 6 | **Reveal** | AppGlyph springs in, "GitFuse", the app's own line: "A Git client for one repo with many submodules." | Drop: full groove, chord hit |
| 3 | 7.0–11.0 | 8 | **Highlight 1 · one flat list** | Caption "Parent + every submodule. One list." Window slides up: sidebar tree with pointer health (Detached · a1b2c3d, 1 to record, in sync) + changes grouped by repo. Commit box types "Login: token refresh + retry on 401"; cursor clicks "Commit across 5 repos…" at 10.5. | Soft key ticks, click on 10.5 |
| 4 | 11.0–15.0 | 8 | **Highlight 2 · the plan** | Sheet drops from the window: "Commit across 5 repos · Nothing has run yet", red pre-flight card "libs/network is on a detached HEAD" with "✓ Create branch feature/login · Added as step 3". Steps 1–5 deepest-first with their commands. Caption "See every git command before it runs." 13.5 click "Run 5 steps" → steps tick done on half-beats with new hashes. | Rising pentatonic plucks per finished step |
| 5 | 15.0–18.0 | 6 | **Highlight 3 · push order** | "Ready to push?" checks pass; "Push order · children first, parent last": 5 numbered commands drop in on half-beats, last one `git push --recurse-submodules=check …` highlighted. Caption "Submodules push first. Parent last." | Plucks per line, whoosh out |
| 6 | 18.0–22.0 | 8 | **Outro** | Glyph + GitFuse, "One change, every repo.", chip chain icons → design-system → network → core → android-app, "For macOS · coming soon". | Final D chord, tail fades |

Captions are all ≤ 7 words and stay settled ≥ 2.1 s.

## Transitions
- 1→2: circular reveal from the center, dark → light (dip through the background, no double exposure).
- 2→3: reveal content lifts and fades out (6.8–7.0), window slides up after.
- 3→4: the click opens the sheet over a dimmed window (native sheet motion).
- 4→5: plan sheet slides out left, push sheet slides in (staggered).
- 5→6: sheet falls away, outro builds on the clean background.
