# WaneBar — spec

What WaneBar reads, how it turns that into what it shows, and the rules it may
not break. The approved screens are [mockups/wane.html](../mockups/wane.html),
menu bar variant **A · Gauges**. Take layout and logic from it; its numbers
are sample data. Since 2026-12-06 the popover rows are one line each
(§6.2) and the glyph has four bars (§6.1); where the mockup differs, this
spec wins.

## 1. Hard rules

1. WaneBar reads limits only through the official CLIs in §3, using the same
   requests they use for their own `/usage` screens. It never reads OAuth
   tokens or credential files, never calls a provider endpoint itself and
   never starts a model turn: no prompt is ever sent to any CLI.
   The one exception is Venice (§3.6), which has no CLI: owner's decision
   of 2026-12-06.
2. WaneBar makes no network requests of its own, except the single Venice
   balance request of §3.6. No telemetry, no update check.
3. Every subprocess runs in its own process group with a timeout, a minimal
   environment (§3.1) and an empty temporary working directory. Its stdin is
   closed or owned by WaneBar. Stdout and stderr are drained concurrently and
   capped. The whole group is terminated (SIGTERM, then SIGKILL after 2 s) and
   reaped when WaneBar has its answer, on timeout, and on quit. At most one
   request per provider is in flight across processes: the app and the
   `wane` CLI take the same `flock` in
   `~/Library/Application Support/WaneBar/locks/` before starting a CLI, and
   wait for it within their timeout. Once quitting starts, no new child is
   launched, and launches already under way are stopped too.
3a. A model turn must never happen by accident. Antigravity gets three guards
   (§3.4): a settings pre-check, a forced setting, and a post-check that
   pauses Gemini if the CLI ever reports a turn or tokens, or ends without
   the answer that proves it did not.
4. WaneBar writes only inside `~/Library/Application Support/WaneBar/`, its own
   `UserDefaults`, and the empty per-call working directories of §3.1 under
   `$TMPDIR`, each removed when its call ends. (The debug render of
   `WANE_SAMPLE=1 WANE_RENDER=<dir>` writes only under `/tmp` or `$TMPDIR`
   and never touches preferences.) Outside the CLIs themselves it reads only
   the Antigravity `settings.json` of §3.4 (only the `disableSlashCommands`
   key), and
   the Venice API key from the Keychain through `/usr/bin/security` (§3.6),
   which is held in memory for the one request and never stored or logged.
5. Account identifiers (email, organisation, account id, user id) are never
   stored, logged or shown. Parsers decode only the fields in §3. Raw CLI
   output never reaches the UI, `state.json` or `wane --json`: errors are
   shown as the fixed messages of §6.2, keyed by error code.
6. Never show a claim the data cannot support. If a field is missing, the row
   says so or is left out; it is never guessed. Gemini's plan tier is not
   reported by the CLI, so the UI says "Antigravity", not a tier.
7. Interface strings, code, comments, docs and commits are English.

## 2. Model

```
Provider      = claude | codex | gemini | opencode | venice   (fixed display order)
WindowKind    = session (5 h) | weekly | monthly | other
Window        { kind, remaining: 0…1, resetsAt: Date?, duration: TimeInterval? }
Balance       { usd: Double, diem: Double }      (Venice only; no maximum, never a bar)
Reading       { provider, plan: String?, windows: [Window], balance: Balance?, fetchedAt: Date }
FetchError    = notInstalled | signedOut | timedOut | exited | malformed
              | noWindows | slashCommandsDisabled | guardTripped | unconfirmed
ProviderState { lastGood: Reading?, error: FetchError?, errorAt: Date?, nextAttempt: Date }
```

`remaining` is the fraction left, clamped to 0…1, everywhere in the code and
the UI. "Used" values from a CLI are converted once, in the parser, as
`(100 - used) / 100` and rounded to 6 decimals, so `used = 80` is exactly
20% left, not 19.99…%. Rounding never turns a value strictly between 0 and
1 into 0 or 1 (0.99999 stays below 100%). A reading with no valid window is `noWindows`.

Numbers from a CLI are validated before use: whole-number fields (JSON-RPC
`id`) must be integral and in range; durations must be positive and under
10⁷ minutes, and match 300 or 10080 exactly to count as session or weekly;
dates outside 2000–2200 are treated as missing.

Window identity: `provider/kind/durationMinutes`; monthly windows use
`provider/monthly/month`, since a month is 28 to 31 days. Cycle: `resetsAt` rounded
to the nearest minute (Claude's `resets_at` jitters by fractions of a second
between calls).

`tightest(reading)` = the window with the lowest `remaining`.

## 3. Sources

Fixtures captured from these exact calls on 2026-11-30 are in
`Tests/WaneCoreTests/Fixtures/` (account fields removed). Versions at capture:
Claude Code 2.1.332, Codex CLI 0.172.0, Antigravity CLI 1.5.17 (re-checked
2026-12-06 with the standalone `agy` 1.5.25: same answer).

### 3.1 Binary lookup

A GUI app does not get the shell's `PATH`, and WaneBar does not start a login
shell to find one. For `claude`, `codex`, `agy` (Antigravity) and `opencode`,
the first executable file of: `~/.local/bin/<name>`,
`/opt/homebrew/bin/<name>`, `/usr/local/bin/<name>`, then where common
installers put one: `~/.opencode/bin` (OpenCode's script), `~/.bun/bin`,
`~/.volta/bin`, `~/.npm-global/bin`, and `~/.nvm/versions/node/*/bin`,
newest Node first. None → `notInstalled`; found but failing to start → `exited`.

Antigravity is the standalone CLI (`curl -fsSL
https://antigravity.google/cli/install.sh | bash`, installs `~/.local/bin/agy`),
signed in on its own. The copy bundled with T3 Code is never used: Google
warned that third-party use of its quota API can get an account flagged,
and WaneBar asks only the CLI the owner installed.

Environment for every child, nothing inherited: `HOME`, `USER`, `LOGNAME`,
`LANG=en_US.UTF-8`, `TMPDIR`, `PATH=<binary's directory>:/usr/bin:/bin:/usr/sbin:/sbin`,
plus the per-provider variables below. Verified on 2026-11-30: all three
calls answer with exactly this environment from an empty directory.

Every child runs in a new empty temporary directory, removed afterwards.

### 3.2 Claude — `get_usage` control request

```
claude -p --input-format stream-json --output-format stream-json --verbose \
  --no-session-persistence --safe-mode --strict-mcp-config \
  --settings '{"disableAllHooks":true}'
```

`--safe-mode` starts without CLAUDE.md, skills and plugins. Protocol, one
JSON object per line, every other stdout line ignored:

1. Send `{"type":"control_request","request_id":"i1","request":{"subtype":"initialize"}}`.
2. Wait for the `control_response` with `response.request_id == "i1"`. If its
   `response.subtype` is not `success` → `exited`.
3. Send `{"type":"control_request","request_id":"u1","request":{"subtype":"get_usage","skip_behaviors":true}}`.
4. Wait for the `control_response` with `request_id == "u1"`.

Timeout 25 s for the whole exchange. Measured: answers in ~0.5 s,
`session.total_cost_usd == 0`. A non-zero `session.total_cost_usd` →
`guardTripped` and Claude pauses like Gemini (§3.4).

From `response.response`:

| Field | Use |
|---|---|
| `subscription_type` | plan: `max` → "Max", `pro` → "Pro", other → capitalised, null → none |
| `rate_limits_available == false` | `noWindows` |
| `rate_limits.five_hour.{utilization, resets_at}` | session window; `remaining = (100 - utilization)/100`; duration 5 h |
| `rate_limits.seven_day.{utilization, resets_at}` | weekly window; duration 7 d |

`utilization` is a percent (0–100; clamp outside values). `resets_at` is
ISO 8601 with an offset, with or without fractional seconds; unparsable →
`resetsAt = nil`. A null window is left out. All other keys are ignored.
`response.subtype == "error"` → `exited`, or `signedOut` when its text
mentions login or authentication (the text is matched, never stored).

### 3.3 Codex — app-server `account/rateLimits/read`

`codex app-server --stdio`, JSON-RPC without the `jsonrpc` field (the
app-server wire format), one JSON object per line:

1. Send `{"id":1,"method":"initialize","params":{"clientInfo":{"name":"wane","version":"<app version>"}}}`.
2. Wait for the reply with `id == 1`; an `error` → `exited`.
3. Send `{"method":"initialized"}` and
   `{"id":2,"method":"account/rateLimits/read","params":null}`.
4. Wait for the reply with `id == 2`.

Lines without an `id` are notifications (e.g. `remoteControl/status/changed`)
and are skipped. Timeout 15 s for the whole exchange. An `error` in the
reply → `exited`, or `signedOut` when its message mentions login or auth.

From `result.rateLimits`:

| Field | Use |
|---|---|
| `planType` | plan, capitalised (`team` → "Team") |
| `primary`, `secondary` `{usedPercent, windowDurationMins, resetsAt}` | one window each; `remaining = (100 - usedPercent)/100`; `resetsAt` is Unix seconds |

Window kind by `windowDurationMins`: 300 → session, 10080 → weekly, anything
else → other with the label from §5.2. A null `primary`/`secondary` is left
out. `rateLimitsByLimitId`, credits and reset credits are ignored.

### 3.4 Gemini — Antigravity `/usage`

```
agy -p /usage --output-format json \
  --settings '{"disableSlashCommands":false}'
```

stdin `/dev/null`, timeout 60 s. Measured: ~2 s, `num_turns 0`,
`usage.total_tokens 0`.

**Why the guards.** With `disableSlashCommands` (setting or
`--disable-slash-commands`), headless mode sends a prompt that starts with
`/` as typed instead of running the command
([docs](https://antigravity.google/docs/cli/reference.md)), so `/usage` would
become a model turn. The docs do not say whether `--settings` overrides a
file setting. So:

1. Pre-check: before each call, read `~/.gemini/antigravity-cli/settings.json`
   if present. `"disableSlashCommands": true`, or a file that is not JSON →
   `slashCommandsDisabled`, no call.
2. Force: pass `--settings '{"disableSlashCommands":false}'` as above.
3. Post-check, whenever stdout is a JSON object and before the exit code is
   considered: the answer must have numeric `num_turns == 0` and
   `usage.total_tokens == 0`. Missing, null or non-numeric counters do not
   confirm it → `guardTripped`. An answer with `status != "SUCCESS"` that
   confirms both counters is an ordinary error (below), not a trip: the CLI
   sends it without `command` when sign-in or the quota request fails. A
   `SUCCESS` answer must also have `command.name == "usage"`, otherwise
   `guardTripped`.
4. Fail closed: no answer within the timeout, stdout over the cap, or a
   clean exit whose stdout is not JSON → `unconfirmed`, which pauses like
   `guardTripped`: nothing proves the call stayed off the model. A non-zero
   exit without JSON (a crash, signed out) stays an ordinary error.

No `AGY_CLI_FORCE_FILE_TOKEN_STORAGE`: with it the CLI stopped signing in
(2026-12-02) while the keychain token kept working, so WaneBar leaves the
token store to the CLI's default.

A tripped guard pauses that provider (Claude's cost check too): it is not
started again, by the app or the `wane` CLI, until the owner resumes it in
Settings or with `wane --resume <provider>`. The pause is stored in
`state.json`, which is the one record of pauses: the provider checks it and
records a new trip while it still holds the provider lock (§1.3), and the
app mirrors it before every refresh and after every write, so a resume
from the CLI is not undone by the app.

From `command.data.groups[]`, only the group whose `name` starts with
"Gemini" (the "Claude and GPT models" group is third-party quota inside
Antigravity and is not shown). Its `buckets[]`:

| Field | Use |
|---|---|
| `window` | `5h` → session, `weekly` → weekly, else other |
| `remaining_fraction` | `remaining` directly; missing → bucket skipped |
| `reset_time` | `resetsAt`; a value in 1970 means "not started" → nil |

Duration: 5 h or 7 d by kind. Plan: always "Antigravity".

Errors: non-zero exit, or `status != "SUCCESS"`. Stderr or the answer's
`error` mentioning sign-in ("authentication required", "log in") →
`signedOut`; otherwise `exited`.
Stdout that is not JSON → `malformed`. No Gemini bucket → `noWindows`.

### 3.5 OpenCode Go — `opencode api experimental.usage.limits`

```
opencode api --standalone experimental.usage.limits
```

The OpenCode CLI's own HTTP API, the route its UI uses for the Go
allowance. `--standalone` runs a private server inside the child's process
group, so nothing outlives the call and the owner's background service is
not touched. stdin `/dev/null`, timeout 20 s. Measured 2026-12-06 (OpenCode
2.4.5): ~0.7 s, no tokens. Binary lookup as §3.1.

From `data.go`, each of `rolling`, `weekly`, `monthly` is
`{percent, limited, resetsAt}`:

| Field | Use |
|---|---|
| `percent` | percent **used** (verified: it grew while a Go model ran); `remaining = (100 - percent)/100` |
| `limited == true` | remaining 0 |
| `resetsAt` | Unix **milliseconds** |
| `rolling` | session window, duration 5 h |
| `weekly` | weekly window, duration 7 d |
| `monthly` | monthly window, duration the calendar month before `resetsAt` (UTC) |

Plan: always "Go". `data == null` → `signedOut` (not signed in to an
OpenCode Console workspace). No meter → `noWindows`. Non-zero exit →
`exited`, or `signedOut` when stderr mentions login or authorisation.
Stdout that is not a JSON object with `data` → `malformed`. `workspace`
and `budgets` are ignored.

### 3.6 Venice — balance over HTTPS

Venice has no CLI. With the owner's approval (2026-12-06) WaneBar makes one
request of its own per refresh:

1. Key: `/usr/bin/security find-generic-password -s <service> -a venice -w`
   for service `wane`, then `agent-sync`; the first non-empty answer. The
   key travels on the child's stdout, never on a command line. None →
   `notInstalled` ("No Venice API key in Keychain."), no request.
2. `GET https://api.venice.ai/api/v1/api_keys/rate_limits` with
   `Authorization: Bearer <key>`, ephemeral `URLSession` (no cache, no
   cookies), timeout 15 s, body capped at 1 MB. It costs nothing and starts
   no model call.

From `data.balances`: `USD` (required, ≥ 0) and `DIEM` (0 when missing).
401/403 → `signedOut` ("Venice did not accept the API key."); other
non-200 → `exited`; no answer → `timedOut`; no valid `USD` → `malformed`.
Everything else in the answer (rate limits, tier, epoch) is ignored.

## 4. Refresh

- One refresh asks the enabled providers concurrently. Default interval
  5 min (setting: 2, 5, 10, 15 min).
- Also refresh: at launch, on wake from sleep, on ⌘R or the refresh button,
  and when the popover opens and the last attempt is older than 60 s.
- On quit, in-flight children are terminated (§1.3) before exit.
- A failure keeps `lastGood` and sets `error`. Retry that provider after 1,
  2, then 5 min, then at the normal interval.
- `lastGood` of each provider and the notification ledger (§7) persist in
  `~/Library/Application Support/WaneBar/state.json`, so the bar is never blank
  after a relaunch. A corrupt file is ignored and replaced; a field that cannot
  be read (another build, an unknown provider) is dropped on its own, so a
  pause is never lost with it. The app and the
  CLI change it only under an exclusive lock on `state.lock` next to it
  (read, merge, write), so neither loses the other's pauses or ledger keys.
  Every write drops ledger keys older than 8 days.
- A reading is **stale** when `now - fetchedAt > max(2 × interval, 15 min)`,
  or when `fetchedAt` is more than a minute in the future (the clock was set
  back). A tick is also due when `now` is before the last attempt, so a
  clock set back does not stop the schedule.

## 5. Derived values

### 5.1 Pace tick (every window with `resetsAt` and `duration`)

```
elapsed  = clamp((duration - (resetsAt - now)) / duration, 0, 1)
even     = 1 - elapsed                       // remaining if spent evenly
delta    = remaining - even
```

No tick when: the reading is stale, `resetsAt` is past, `remaining` is 0,
`duration` is missing or 0, or `elapsed < 0.05` (too early to judge; this
also covers the first minutes after a reset). Otherwise the tick sits at
`even` on every bar, 5 h windows included. There is no pace text (no
"under pace", no run-out estimate, owner's decision 2026-12-06): the fill
ending left of the tick says it, and the fill colour still means only the
§5.3 levels.

### 5.2 Text

- Percent: `floor(remaining × 100 + 1e-6)` + "%" (so 0.2 shows 20%, 0.9999
  shows 99%; "100%" only when remaining is 1).
- Reset: under 6 hours away a countdown, "in 1h 48m" ("in 13m"; minutes
  round up). Otherwise the day and time, rounded to the minute: "Today
  6:29 am", "Tomorrow 2:00 am" (by calendar day in the local time zone),
  else "Wed 2:45 am"; more than 6 days away the weekday is ambiguous, so the
  date: "Jan 3 12:00 am". Past → "Resetting…". The CLI and notifications
  prefix it: "Resets in 1h 48m", "Resets today 6:29 am". The row tooltip
  always gives the clock time.
- Money: "$12.34", whole cents rounded down, so a balance never shows
  more than it is.
- Window labels: session "5h", weekly "Week", monthly "Month", other by
  duration ("30d", "24h").
- "Updated 2m ago" from the newest `fetchedAt`; "Updated just now" under 60 s.
- Stale block tag: "47m old" / "3h old".

### 5.3 Levels

`low` when `remaining <= 0.20 + 1e-6`, `critical` when `<= 0.05 + 1e-6`; the
same comparison for every threshold. Colour appears only in the popover:
amber for low, red for critical, on the fill and the value.

## 6. Interface

### 6.1 Menu bar (variant A · Gauges)

- A template `NSImage`, 18 × 16 pt, four 3 pt vertical bars at x = 0, 5,
  10, 15 (radius 1.25, track 24% alpha, fill clipped to the track), in fixed
  order Claude · Codex · Gemini · OpenCode. Venice has no
  fraction and no bar. Each bar: a track at 24% alpha and a fill at full
  alpha whose height is `tightest(reading).remaining` of that provider.
  Minimum visible fill 1.5 pt when remaining > 0.
- 0% left: the full track, no fill. No reading at all, or disabled: no
  track, only a 1.5 pt stub at the bottom at 24% alpha, so "empty" and
  "unknown" look different. Stale reading: the fill at 50% alpha.
- No number next to the glyph: one percentage cannot say whose limit it is,
  and the bars already show which provider is low. Exact values are in the
  popover; the accessibility label speaks them.
- No colour, ever.
- Accessibility label: "WaneBar: Claude 94%, Codex 58%, Gemini 18%, OpenCode
  82% left, Venice $25.00".

### 6.2 Popover

`MenuBarExtra` with `.window` style, width 330 pt. Every surface and text
colour is opaque and set per scheme (background #1E1E1E / #FFFFFF, card
#29292B / #F5F5F7, track #3D3D40 / #E1E1E6, healthy fill #98989D /
#8E8E93, secondary text #A1A1A6 / #6E6E73): the translucent material and
semi-transparent or vibrant fills let the desktop show through, washing
the popover out over a light desktop and muddying it over a dark one. As in the mockup:

- Header: "WaneBar" 12 pt medium secondary, "Updated 2m ago" 11 pt tertiary.
- One card per enabled provider (radius 9 continuous, fill primary at 5%
  dark / 3.5% light, 0.5 pt border at 9% / 6%, 11 × 8 pt padding, 6 pt
  apart, 10 pt from the popover edge; no dividers): colour dot (7 pt,
  centred; OpenCode #32ADE6, Venice neutral #8E8E93), name, plan, and a
  "Low" pill when its tightest window is low. Header 18 pt, rows 20 pt high,
  2 pt apart.
- A window row is one line on a 286 pt grid: label (38) · bar (flexible)
  · reset day and time (104, right-aligned, 10.5 pt, §5.2) · percent (40),
  6 pt gaps. Healthy values stay quiet: fill primary at 52% dark / 40% light
  (65% with Increased Contrast) on a 6 pt track, percent 12 pt medium at 82%.
  Low and critical: full-colour fill and 12.5 pt semibold value (low text
  #A85B00 in light mode for contrast). The pace tick (§5.1) is a 1.5 × 9 pt
  capsule at 85% primary in a 3.5 pt gap cut through track and fill.
  No sub-line and no compact mode.
- Venice: a value row, "USD · Balance · $25.00" (amount 13 pt semibold,
  right-aligned), no track; a second "DIEM · Daily allowance" row only when
  DIEM is not 0.
- Motion: bars and numbers ease to new values (snappy 0.3 s, numeric text
  transition); the refresh icon spins while a refresh runs. With Reduce
  Motion none of it moves and the icon dims instead.
- Stale: rows at 65% opacity, pill "47m old". Error with a last reading: red text in a
  red-tinted box, "<message>. Retrying at 1:15 pm." Error without a reading: the message
  only. Messages, fixed per code:
  - `notInstalled`: "<CLI> not found."
  - `signedOut`: "Signed out of <CLI>. Sign in again from <where>." (Claude
    and Codex: "the <name> CLI"; Gemini: "Signed out of the Antigravity
    CLI. Sign in again by running agy.")
  - `timedOut`: "<CLI> did not answer in time."
  - `exited` / `malformed`: "<CLI> returned an error." / "<CLI> returned
    something WaneBar cannot read."
  - `noWindows`: "<CLI> reported no limits."
  - `slashCommandsDisabled`: "Slash commands are off in Antigravity
    settings, so /usage would reach the model. Not asking."
  - `guardTripped` and `unconfirmed`: "Paused: <CLI> may have used the
    model for a quota check. Turn it back on in Settings."
- Footer: refresh button (spins while a refresh runs) and a gear menu:
  Launch at login ✓, Settings… (⌘,), Quit WaneBar (⌘Q).
- Hover on a ticked bar shows "Even spend would leave 43% now."; on the
  reset column, "Resets Sun 8:00 am".

### 6.3 Settings window

Providers: a switch per provider with its source line ("get_usage · no
tokens", "app-server · no tokens", "agy /usage · no tokens", "opencode
usage limits · no tokens", "api.venice.ai balance · key in Keychain") and
current status. Behaviour: Refresh every, Notify (20% and 5%
/ 5% only / Off), Launch at login (`SMAppService.mainApp`).

## 7. Notifications

`UNUserNotificationCenter`. Permission is requested when notifications are
on (the default) at first launch, and again when the owner turns them on.

Transitions compare a fresh reading with the previous reading of the same
window (§2 identity), which may come from `state.json`. With no previous
reading the fresh one is only a baseline: nothing fires.

- Crossing: within one known cycle that has not ended (both readings have
  the same `resetsAt` minute, and it is still ahead), `remaining` went from
  above a threshold to at or below it. Windows are matched by identity, and
  by order when one reading has several windows with the same identity. If one step crosses several (21% → 4%), one notification for
  the lowest; all crossed thresholds are recorded. Title "Gemini weekly at
  18%", body "Resets Thu 8:00 am." (§5.2).
- Back: the cycle changed (new `resetsAt` later than the old one), the old
  cycle had crossed a threshold, and `remaining` is higher than before.
  Title "Codex 5h window is back", body "<actual>% now. It was at 4% before
  the reset."
- Ledger key `windowIdentity/cycle/threshold` (or `/back`); each key fires
  once. A key is written only after `add(_:)` succeeds. Keys older than 8
  days are dropped.

## 8. Packaging

SwiftPM only, no Xcode project. Targets: `WaneCore` (library: model,
parsers, process runner, providers, pace, scheduler, ledger), `WaneApp`
(SwiftUI app), `wane` (CLI). `Scripts/bundle.sh` assembles
`build/WaneBar.app` (Info.plist with `LSUIElement`, bundle id
`dev.ndmik.wane`, the icon `Bundling/AppIcon.icns`), signs it ad hoc, and with `--install` copies it to
`/Applications` and restarts it.

The app was called Wane until 2026-12-07. The bundle id, the Keychain service
`wane` and the CLI name keep the old name, so settings, the notification
permission and the stored Venice key carry over. The old
`~/Library/Application Support/Wane/` folder is moved to `WaneBar/` the first
time either the app or the CLI opens the state, unless `WaneBar/` exists.
`--install` removes the old `/Applications/Wane.app`.

The `wane` CLI: `wane` prints one line per window
(`Codex  Week  58%  resets Fri 10:20 pm`; Venice: `Venice  USD  $25.00  balance`);
`wane --json` prints the readings and error codes as JSON;
`wane --resume <provider>` lifts a guard pause. Exit 0 if at least one
provider answered. Ctrl-C kills the CLIs' process groups at once.

## 9. Later, not in plan 1

- Codex free rate-limit reset credits (`rateLimitResetCredits`).
- Claude per-model weekly limits (`rate_limits.limits[]` with `scope`) and
  the Antigravity "Claude and GPT models" group, if they ever matter.
