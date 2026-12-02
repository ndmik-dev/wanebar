# Wane — spec

What Wane reads, how it turns that into what it shows, and the rules it may
not break. The approved screens are [mockups/wane.html](../mockups/wane.html),
menu bar variant **A · Gauges**. Take layout and logic from it; its numbers
are sample data.

## 1. Hard rules

1. Wane reads limits only through the official CLIs in §3, using the same
   requests they use for their own `/usage` screens. It never reads OAuth
   tokens or credential files, never calls a provider endpoint itself and
   never starts a model turn: no prompt is ever sent to any CLI.
2. Wane makes no network requests of its own. No telemetry, no update check.
3. Every subprocess runs in its own process group with a timeout, a minimal
   environment (§3.1) and an empty temporary working directory. Its stdin is
   closed or owned by Wane. Stdout and stderr are drained concurrently and
   capped. The whole group is terminated (SIGTERM, then SIGKILL after 2 s) and
   reaped when Wane has its answer, on timeout, and on quit. At most one
   request per provider is in flight across processes: the app and the
   `wane` CLI take the same `flock` in
   `~/Library/Application Support/Wane/locks/` before starting a CLI, and
   wait for it within their timeout. Once quitting starts, no new child is
   launched, and launches already under way are stopped too.
3a. A model turn must never happen by accident. Antigravity gets three guards
   (§3.4): a settings pre-check, a forced setting, and a post-check that
   pauses Gemini if the CLI ever reports a turn or tokens.
4. Wane writes only inside `~/Library/Application Support/Wane/`, its own
   `UserDefaults`, and the empty per-call working directories of §3.1 under
   `$TMPDIR`, each removed when its call ends. (The debug render of
   `WANE_SAMPLE=1 WANE_RENDER=<dir>` writes only under `/tmp` or `$TMPDIR`
   and never touches preferences.) Outside the CLIs themselves it reads only
   `~/.t3/tools/antigravity-acp/…/active.json`, the listing of
   `~/.t3/userdata/providers/antigravity/`, and the two Antigravity
   `settings.json` files of §3.4 (only the `disableSlashCommands` key).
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
Provider      = claude | codex | gemini          (fixed display order)
WindowKind    = session (5 h) | weekly | other
Window        { kind, remaining: 0…1, resetsAt: Date?, duration: TimeInterval? }
Reading       { provider, plan: String?, windows: [Window], fetchedAt: Date }
FetchError    = notInstalled | signedOut | timedOut | exited | malformed
              | noWindows | slashCommandsDisabled | guardTripped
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

Window identity: `provider/kind/durationMinutes`. Cycle: `resetsAt` rounded
to the nearest minute (Claude's `resets_at` jitters by fractions of a second
between calls).

`tightest(reading)` = the window with the lowest `remaining`.

## 3. Sources

Fixtures captured from these exact calls on 2026-11-30 are in
`Tests/WaneCoreTests/Fixtures/` (account fields removed). Versions at capture:
Claude Code 2.1.332, Codex CLI 0.172.0, Antigravity CLI 1.5.17 (T3-bundled).

### 3.1 Binary lookup

A GUI app does not get the shell's `PATH`, and Wane does not start a login
shell to find one. For `claude` and `codex`, the first executable file of:
`~/.local/bin/<name>`, `/opt/homebrew/bin/<name>`, `/usr/local/bin/<name>`.
None → `notInstalled`.

Antigravity: `~/.t3/tools/antigravity-acp/darwin-arm64/active.json` →
`releaseId`; binary is `…/darwin-arm64/versions/<releaseId>/antigravity`.
Profile (`GEMINI_HOME`): the only directory in
`~/.t3/userdata/providers/antigravity/`; if there are several, the most
recently modified one, and Settings shows the first 8 characters of its
name. Missing → `notInstalled`.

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
GEMINI_HOME=<profile> \
  <antigravity binary> -p /usage --output-format json \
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

1. Pre-check: before each call, read `<profile>/antigravity-acp/settings.json`
   and `~/.gemini/antigravity-cli/settings.json` (each if present). Any
   `"disableSlashCommands": true` → `slashCommandsDisabled`, no call.
2. Force: pass `--settings '{"disableSlashCommands":false}'` as above.
3. Post-check, whenever stdout is a JSON object and before the exit code is
   considered: the answer must have numeric `num_turns == 0` and
   `usage.total_tokens == 0`. Missing, null or non-numeric counters do not
   confirm it → `guardTripped`. An answer with `status != "SUCCESS"` that
   confirms both counters is an ordinary error (below), not a trip: the CLI
   sends it without `command` when sign-in or the quota request fails. A
   `SUCCESS` answer must also have `command.name == "usage"`, otherwise
   `guardTripped`.

No `AGY_CLI_FORCE_FILE_TOKEN_STORAGE`: with it the CLI stopped signing in
(2026-12-02) while the keychain token kept working, so Wane leaves the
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

## 4. Refresh

- One refresh asks the enabled providers concurrently. Default interval
  5 min (setting: 2, 5, 10, 15 min).
- Also refresh: at launch, on wake from sleep, on ⌘R or the refresh button,
  and when the popover opens and the last attempt is older than 60 s.
- On quit, in-flight children are terminated (§1.3) before exit.
- A failure keeps `lastGood` and sets `error`. Retry that provider after 1,
  2, then 5 min, then at the normal interval.
- `lastGood` of each provider and the notification ledger (§7) persist in
  `~/Library/Application Support/Wane/state.json`, so the bar is never blank
  after a relaunch. A corrupt file is ignored and replaced. The app and the
  CLI change it only under an exclusive lock on `state.lock` next to it
  (read, merge, write), so neither loses the other's pauses or ledger keys.
  Every write drops ledger keys older than 8 days.
- A reading is **stale** when `now - fetchedAt > max(2 × interval, 15 min)`.

## 5. Derived values

### 5.1 Pace (weekly and session windows with `resetsAt` and `duration`)

```
elapsed  = clamp((duration - (resetsAt - now)) / duration, 0, 1)
even     = 1 - elapsed                       // remaining if spent evenly
delta    = remaining - even
```

No pace text and no tick when: the reading is stale, `resetsAt` is past,
`remaining` is 0, `duration` is missing or 0, or `elapsed < 0.05` (too early
to judge; this also covers the first minutes after a reset). Otherwise:

- `delta >= 0` → "under pace".
- `-0.10 < delta < 0` → "slightly ahead of pace".
- `delta <= -0.10` → "Runs out ~<when> · resets <day>" (short enough for one
  line at 330 pt; sub-lines may still wrap, never truncate), with
  `rate = (1 - remaining) / (elapsed × duration)` and
  `runOut = now + remaining / rate`, rounded to 5 minutes. At a constant rate
  the window lasts exactly when `remaining >= 1 - elapsed`, so any negative
  delta runs out before the reset; there is no separate "ahead" case.
The pace tick on a bar sits at `even`. Pace is shown for weekly windows in
the full popover; session windows show only "Resets in …".

### 5.2 Text

- Percent: `floor(remaining × 100 + 1e-6)` + "%" (so 0.2 shows 20%, 0.9999
  shows 99%; "100%" only when remaining is 1).
- "Resets in 1h 48m" when < 24 h away, else "Resets Sun 8:00 am". Past →
  "Resetting…".
- Window labels: session "5h", weekly "Week", other by duration ("30d", "24h").
- "Updated 2m ago" from the newest `fetchedAt`; "Updated just now" under 60 s.
- Stale block tag: "47m old" / "3h old".

### 5.3 Levels

`low` when `remaining <= 0.20 + 1e-6`, `critical` when `<= 0.05 + 1e-6`; the
same comparison for every threshold. Colour appears only in the popover:
amber for low, red for critical, on the fill and the value.

## 6. Interface

### 6.1 Menu bar (variant A · Gauges)

- A template `NSImage`, 18 × 16 pt, three vertical bars in fixed order
  Claude · Codex · Gemini. Each bar: a track at 28% alpha and a fill at full
  alpha whose height is `tightest(reading).remaining` of that provider.
  Minimum visible fill 1.5 pt when remaining > 0.
- 0% left: the full track, no fill. No reading at all, or disabled: no
  track, only a 1.5 pt stub at the bottom at 28% alpha, so "empty" and
  "unknown" look different. Stale reading: the fill at 50% alpha.
- No number next to the glyph: one percentage cannot say whose limit it is,
  and the bars already show which provider is low. Exact values are in the
  popover; the accessibility label speaks them.
- No colour, ever. The image is regenerated only when a value changes.
- Accessibility label: "Wane: Claude 94%, Codex 58%, Gemini 18% left".

### 6.2 Popover

`MenuBarExtra` with `.window` style, width 330 pt. As in the mockup:

- Header: "Wane", right side "Updated 2m ago".
- One block per enabled provider: colour dot (7 pt), name, plan, "Low" tag
  when its tightest window is low. Rows: label, bar (weekly bars carry the
  pace tick), percent, and the sub-line from §5.
- Compact mode (setting) hides the sub-lines.
- Stale: block dimmed, tag "47m old". Error with a last reading: red line
  "<message>. Retrying at 1:15 pm." Error without a reading: the message
  only. Messages, fixed per code:
  - `notInstalled`: "<CLI> not found."
  - `signedOut`: "Signed out of <CLI>. Sign in again from <where>." (Claude
    and Codex: "the <name> CLI"; Gemini: "T3 Code")
  - `timedOut`: "<CLI> did not answer in time."
  - `exited` / `malformed`: "<CLI> returned an error." / "<CLI> returned
    something Wane cannot read."
  - `noWindows`: "<CLI> reported no limits."
  - `slashCommandsDisabled`: "Slash commands are off in Antigravity
    settings, so /usage would reach the model. Not asking."
  - `guardTripped`: "Paused: <CLI> reported model usage for a quota check.
    Turn it back on in Settings."
- Footer: refresh button (spins while a refresh runs) and a gear menu:
  Compact mode ✓, Launch at login ✓, Settings… (⌘,), Quit Wane (⌘Q).
- Hover on a weekly bar shows the tooltip "Even spend would leave 43% now."
  Nothing else.

### 6.3 Settings window

Providers: a switch per provider with its source line ("get_usage · no
tokens", "app-server · no tokens", "agy /usage · T3 profile") and current
status. Behaviour: Refresh every, Notify (20% and 5%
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
  18%", body the run-out line if any, else "Resets Thursday."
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
`build/Wane.app` (Info.plist with `LSUIElement`, bundle id
`dev.ndmik.wane`), signs it ad hoc, and with `--install` copies it to
`/Applications` and restarts it.

The `wane` CLI: `wane` prints one line per window
(`Codex  Week  58%  resets Fri 10:20 pm  slightly ahead of pace`);
`wane --json` prints the readings and error codes as JSON;
`wane --resume <provider>` lifts a guard pause. Exit 0 if at least one
provider answered. Ctrl-C kills the CLIs' process groups at once.

## 9. Later, not in plan 1

- Serve Gemini to T3 Code from Wane (replaces the
  `local.agy-quota-server` launch agent and its Python script).
- Codex free rate-limit reset credits (`rateLimitResetCredits`).
- Claude per-model weekly limits (`rate_limits.limits[]` with `scope`) and
  the Antigravity "Claude and GPT models" group, if they ever matter.
