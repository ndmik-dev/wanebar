# Plan 1 — Wane MVP

> Execute task by task, in order. Tick each `- [ ]` step as you finish it;
> this file is the progress record. Read [AGENTS.md](../../AGENTS.md) first.

**Goal:** a menu bar app that shows the remaining Claude, Codex and Gemini
limits as in [mockups/wane.html](../../mockups/wane.html) (variant A), with
pace, stale and error states, settings, launch at login and notifications,
plus a `wane` CLI that prints the same readings.

**Architecture:** `WaneCore` holds everything testable: model, parsers,
process runner, providers, pace and text, refresh scheduler, notification
ledger, persisted state. `WaneApp` is SwiftUI (`MenuBarExtra` `.window`) and
AppKit only for the template glyph. `wane` is a thin CLI over `WaneCore`.

**Tech:** Swift 6 language mode, macOS 14+, swift-testing, no dependencies.

**Spec:** [docs/SPEC.md](../SPEC.md).

## Global constraints

- All public types are `Sendable`. Time comes from an injected clock
  (`now: () -> Date`); tests never sleep for real longer than 3 s in total.
- Tests never start the real `claude`, `codex` or Antigravity binaries and
  never read `~/.t3`, `~/.claude`, `~/.codex`. Provider tests run fake
  executables (shell scripts written to a temporary directory) that replay
  the fixtures.
- Paths come from a `Paths` value with the SPEC §3.1 defaults; tests pass
  temporary roots.

## Review focus

1. A CLI that hangs, prints nothing, prints half a line and exits, prints a
   20 MB line, exits non-zero, or ignores SIGTERM: Wane returns an error
   within the timeout + 2 s and leaves no child process. [Task 5]
2. Fixture variants: null windows, missing fields, `utilization` above 100
   or below 0, `resetsAt` in the past, 1970 reset times, unknown window
   durations, extra unknown keys, JSON-RPC notifications before the reply:
   no crash, no invented values. [Tasks 3, 6]
3. Pace at `elapsed` 0, 0.05, 1, at `remaining` 0 and 1, `resetsAt` in the
   past, and a `duration` of 0: no division by zero, no NaN in the UI.
   [Task 4]
4. A failing provider never blanks the others, and its last good reading
   stays visible with its age. [Task 8]
5. Notifications fire once per window and threshold, survive a relaunch
   without repeating, and do not fire for an old reading loaded from disk.
   [Task 13]
6. Nothing in the output or `state.json` contains an account id, email or
   raw CLI output. [Tasks 3, 8]
7. Antigravity never runs `/usage` when slash commands could be disabled,
   and stops after one reported turn. [Tasks 3, 6]

## Tasks

### Task 1 — Package and empty app

- [ ] `Package.swift`: products `WaneCore` (library), `wane` and `WaneApp`
  (executables); test target `WaneCoreTests` with `Fixtures` copied as
  resources.
- [ ] `WaneApp`: a `MenuBarExtra` with a placeholder system image and a
  "Quit Wane" button. `Bundling/Info.plist` (`LSUIElement`,
  `dev.ndmik.wane`, English only), `Scripts/bundle.sh [--install]` modelled
  on Dogear's.
- [ ] `swift build`, `swift test` (one trivial test), `Scripts/bundle.sh
  --install` puts `/Applications/Wane.app` in place; it launches with no Dock
  icon, its menu bar item shows, and Quit works.
- [ ] Spike in the installed app, before the real UI is built: a test
  template glyph (three bars at 100/50/0% and a stub) is legible in the
  real menu bar; the `.window` popover opens; `SettingsLink` brings a
  settings window to front; `SMAppService.mainApp.register()` reports
  `.enabled`; one test notification is delivered. Reinstall the ad-hoc
  build once and check the notification permission and login item survive.
  Write what you found under this step; adjust SPEC §6–§8 if something
  does not work as written.

### Task 2 — Model, levels and text

- [x] Types from SPEC §2. `Level` from §5.3. Text from §5.2 with an injected
  calendar and locale `en_US_POSIX` time style ("8:00 am").
- [x] Tests: percent rounding (0.999 → 99%), every "Resets …" form, labels.

### Task 3 — Parsers

- [x] `ClaudeParser`, `CodexParser`, `AntigravityParser`:
  bytes in, `Reading` or `FetchError` out, per SPEC §3.2–3.4.
- [x] Tests on the three fixtures plus the variants in Review focus 2, plus:
  `used = 80` gives exactly 20% and level low; `used = 95` gives critical;
  `resets_at` with and without fractional seconds; no valid window gives
  `noWindows`; the Antigravity post-check (`num_turns 1`, tokens > 0,
  another `command.name`) gives `guardTripped`. One test asserts the
  encoded `Reading` contains no account key or value from the fixtures.

### Task 4 — Pace

- [x] `Pace.evaluate(window, now)` → `under | slightlyAhead | runsOut(Date) |
  none` (no `ahead`: see SPEC §5.1), plus `even` for the tick, per SPEC §5.1.
- [x] Tests: Review focus 3, and the three mockup cases (Claude 94% under,
  Codex 58% slightly ahead, Gemini 18% runs out before reset).

### Task 5 — Process runner

- [x] `ChildProcess` (the runner): spawns in a new process group with the exact
  environment and an empty temporary cwd (SPEC §1.3, §3.1). An interactive
  session API: `send(line)`, `next() async -> line` (stdout, one JSON
  object per line, 1 MB per line cap), so providers can wait for a reply
  before sending the next request. A collect-until-exit mode for
  Antigravity (stdout capped at 4 MB). Stderr is drained concurrently and
  discarded except for a 16 KB tail used only for error matching.
  Terminate = SIGTERM to the group, SIGKILL after 2 s, then `waitpid`.
- [x] Tests with fake scripts for each case in Review focus 1, plus: a
  script that floods stderr while the reply is on stdout; a script whose
  own child keeps the pipe open after it exits; an interactive fake that
  answers only after receiving the previous request; `terminateAll()`
  during a run (what quit uses). Assert no process of the group remains.

### Task 6 — Binary lookup and providers

- [x] `Paths` lookup (SPEC §3.1) and `ClaudeProvider`, `CodexProvider`,
  `GeminiProvider`, each `fetch() async -> Result<Reading, FetchError>`.
  Claude's temporary working directory is removed afterwards.
- [x] Tests: fake executables that check their arguments, environment and
  the order of requests, then print the fixture; signed-out and
  not-installed paths; Antigravity pre-check with `disableSlashCommands:
  true` in either settings file never starts the binary; `guardTripped`
  pauses the provider.

### Task 7 — `wane` CLI

- [x] Text and `--json` output per SPEC §8, exit codes.
- [x] Live smoke run on this Mac (the only step allowed to start the real
  CLIs): all three providers answer; record the output in the task notes.

  2026-11-30, 2.3 s wall time, exit 0, no `claude -p`, `app-server --stdio`
  or `antigravity -p` process left afterwards:

      Claude  5h    86%  resets in 4h 25m
      Claude  Week  89%  resets Sun 8:00 am · under pace
      Codex   5h    51%  resets in 4h 31m
      Codex   Week  38%  runs out ~Wed 7:10 pm at this pace · resets Fri
      Gemini  5h    89%  resets in 3m
      Gemini  Week  13%  runs out ~Tue 3:35 pm at this pace · resets Thu

  Found on the way: windows are now sorted session → weekly (Antigravity
  sends weekly first), and day-and-time resets round to the minute
  (Claude sends 05:59:59.56).

**Codex review gate 1** (Tasks 1–7).

### Task 8 — Store and refresh

- [x] `UsageStore` (`@MainActor`, `@Observable`): per-provider
  `ProviderState`, refresh triggers and backoff (SPEC §4), stale flag,
  persisted `state.json` (atomic write; corrupt file ignored).
- [x] Tests with fake providers and a manual clock: concurrency (one in
  flight per provider), backoff sequence, failure keeps `lastGood`,
  persistence round trip, Review focus 4 and 6.

### Task 9 — Menu bar glyph

- [x] `GaugeGlyph.image(_: [GaugeBar])` → template `NSImage` per SPEC
  §6.1; `MenuBarModel` logic (number or not, which number, accessibility
  label) in `WaneCore`.
- [x] Tests for label logic; render the glyph for 1.0/0.5/0.0/nil into PNGs
  under `/tmp/wane-glyph` and look at them. (Done in the Task 1 spike:
  1×/2× renders show full, half, empty track, stale and the unknown stub
  as distinct.)

### Task 10 — Popover

- [x] SwiftUI views per SPEC §6.2 and the mockup, light and dark, compact
  mode, all states. Gear menu, ⌘R, ⌘, and ⌘Q.
- [x] `WANE_SAMPLE=1` starts the app with the mockup's sample data and
  no providers, cycling through the states with ⌘1…⌘4 (normal, low,
  stale/error, empty). Capture light and dark with `screencapture` by hand,
  compare with the mockup side by side, fix differences.

  `screencapture` returns black here (no Screen Recording permission for
  the terminal), so `WANE_SAMPLE=1 WANE_RENDER=<dir>` renders every scene
  offscreen with `ImageRenderer` instead (footer controls render as
  placeholders there). Fixed after comparing: the pace tick made weekly
  bars thicker; the empty state had no text.

**Codex review gate 2** (Tasks 8–10), including the captures.

### Task 11 — Settings and launch at login

- [x] Settings window per SPEC §6.3, opened from the gear menu (activates
  the app so the window comes to front). `SMAppService.mainApp` for launch
  at login, its state read back, not assumed. (Status is re-read whenever
  the popover or Settings opens. Window focus and the login item in the
  installed app: waiting for the owner's check, see Task 1 spike.)

### Task 12 — Notifications

- [x] `NotificationLedger` in `WaneCore` (SPEC §7) and delivery through
  `UNUserNotificationCenter` in the app.
- [x] Tests for Review focus 5, plus: first reading after launch with no
  previous one fires nothing; 21% → 4% fires one notification (5%) and
  records both thresholds; Claude's `resets_at` jitter of < 1 s is the same
  cycle; a failed `add(_:)` does not write the ledger key.

### Task 13 — Install and run

- [ ] `Scripts/bundle.sh --install`; run for an hour; check that the bar
  matches `wane` output, sleep/wake triggers a refresh, and no `claude`,
  `codex` or `antigravity` child process lingers (`pgrep -fl`).
- [x] README: what it is, build, install, the sources it reads.

**Codex review gate 3** (Tasks 11–13).
