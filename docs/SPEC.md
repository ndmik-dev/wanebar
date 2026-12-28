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
   Two exceptions, neither of which has a CLI for it: Venice (§3.6, owner's
   decision of 2026-12-06) and Krea (§3.8, owner's decision of 2026-12-28),
   where WaneBar holds an OAuth login of its own and never another tool's.
2. WaneBar makes no network requests of its own, except the Venice balance
   request of §3.6 and the Krea requests of §3.8. No telemetry, no update check.
3. Every subprocess runs in its own process group with a timeout, a minimal
   environment (§3.1) and an empty working directory: a temporary one per
   call, except OpenCode's, which is one persistent folder (§3.1). Its stdin is
   closed or owned by WaneBar. Stdout and stderr are drained concurrently and
   capped. The whole group is terminated (SIGTERM, then SIGKILL after 2 s) and
   reaped when WaneBar has its answer, on timeout, and on quit. At most one
   request per provider is in flight across processes: the app and the
   `wane` CLI take the same `flock` in
   `~/Library/Application Support/WaneBar/locks/` before starting a CLI, and
   wait for it within their timeout. Once quitting starts, no new child is
   launched, and launches already under way are stopped too.
3a. A model turn must never happen by accident. Antigravity is asked only
   through `agy usage`, a subcommand that takes no prompt, and only when the
   CLI is new enough to have it; a post-check pauses Gemini if the answer
   ever reports a turn or tokens (§3.4).
4. WaneBar writes only inside `~/Library/Application Support/WaneBar/` (`state.json`,
   `state.json.pauses`, `accounts.json`, `credit.json`, `krea-renewal.json`, locks, the empty
   `opencode-cwd/`, and `ant/`, which only the Anthropic CLI writes), its own
   `UserDefaults`, its Krea login in the Keychain (§3.8), and the empty per-call working directories of §3.1 under
   `$TMPDIR`, each removed when its call ends or fails to start. (The debug render of
   `WANE_SAMPLE=1 WANE_RENDER=<dir>` writes only under `/tmp` or `$TMPDIR`
   and never touches preferences.) Outside the CLIs themselves it reads only
   the Venice API key and its own Krea login from the Keychain through
   `/usr/bin/security`, held in memory for the requests of one check, never
   logged and never on a command line.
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
Provider      = claude | codex | gemini | opencode | anthropic | krea | venice   (fixed display order)
WindowKind    = session (5 h) | weekly | monthly | other
Window        { kind, remaining: 0…1, resetsAt: Date?, duration: TimeInterval?, dayOnly: Bool? }
Balance       { usd: Double, diem: Double, asOf: Date? }   (Venice; with `asOf`, the Anthropic estimate)
Reading       { provider, account: String?, plan: String?, windows: [Window], balance: Balance?,
                units: Double?, planUnits: Double?,
                fetchedAt: Date }                          (`units`, `planUnits`: Krea)
SourceID      { provider, account: String? }   raw "codex", or "codex:<id>" for an extra account
FetchError    = notInstalled | signedOut | timedOut | exited | malformed
              | noWindows | outdated | guardTripped | accountMissing | notConfigured
              | noOrganization
ProviderState { lastGood: Reading?, error: FetchError?, lastAttempt: Date?, nextAttempt: Date, failures: Int }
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

Window identity: `source/kind/durationMinutes` (source is the raw
`SourceID`, so the default source keeps `codex/...`); monthly windows use
`source/monthly/month`, since a month is 28 to 31 days. Cycle: `resetsAt` rounded
to the nearest minute (Claude's `resets_at` jitters by fractions of a second
between calls).

`tightest(reading)` = the window with the lowest `remaining`.

### 2.1 Accounts

A *source* is one login of a provider's CLI. Every provider has its default
source, the CLI's own home (`account` absent). Claude, Codex and OpenCode
can have extra profiles listed in
`~/Library/Application Support/WaneBar/accounts.json`, which Settings writes
and the app and the `wane` CLI read:

```
{ "defaultLabels": { "codex": "Work" },
  "extra": [ { "id": "3fa9c2d1", "provider": "codex", "label": "Personal",
               "home": "~/.codex-personal" } ] }
```

- `id`: 8 lowercase hex characters made by WaneBar; never taken from a CLI.
- `label`: the owner's name for it, 1–16 letters, digits or spaces,
  starting with a letter or digit, unique per provider (case-insensitive).
  Anything else (an email, a path) is rejected, so no account identifier
  can be shown through it.
- `home`: the profile folder. The child receives `CLAUDE_CONFIG_DIR` (Claude),
  `CODEX_HOME` (Codex), or `XDG_DATA_HOME` (OpenCode). Default logins keep
  their normal environment. Reject duplicate folders, including symlinks
  and the defaults in `~/.claude`, `~/.codex`, and `~/.local/share`.
  OpenCode needs an existing `opencode/opencode.db` under the data root.
  Check the file identity only. Never read the database or switch accounts.
- A missing or unreadable file means no extra accounts; a bad entry is
  dropped on its own, and so is an entry whose folder another source
  already uses. Settings saves the file before applying a change; a change
  that cannot be saved is not applied. The app reads the file at launch: a
  hand edit takes effect after a relaunch (the CLI reads it on every run). WaneBar never scans for homes and never reads credential contents.
- Order: providers in §2 order, the default source first, extras in file
  order. Name: the provider name while it has one source ("Codex"); with
  more, the provider name and label ("Codex Personal"; the default source
  shows its `defaultLabels` entry, or only "Codex" without one).
- Pauses (§3.4) and the cross-process lock (§1.3) stay per provider: the
  sources of one provider are asked one after another, each with its own
  timeout.

## 3. Sources

Fixtures captured from these exact calls on 2026-11-30 are in
`Tests/WaneCoreTests/Fixtures/` (account fields removed). Versions at capture:
Claude Code 2.1.332, Codex CLI 0.172.0, Antigravity CLI 1.5.17 (re-checked
2026-12-06 with the standalone `agy` 1.5.25: same answer).

### 3.1 Binary lookup

A GUI app does not get the shell's `PATH`, and WaneBar does not start a login
shell to find one. For `claude`, `codex`, `agy` (Antigravity), `opencode` and `ant`,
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
plus the profile variable for extra accounts (§2.1) and the per-provider
variables below. Verified on 2026-11-30: all three
calls answer with exactly this environment from an empty directory.

Every child runs in a new empty temporary directory, removed afterwards,
except OpenCode. OpenCode records each folder it runs in as a project in its
own database, so a new folder per check would add a row every few minutes.
All its checks run in `~/Library/Application Support/WaneBar/opencode-cwd/`:
created with mode 0700 when missing, kept empty by WaneBar, and never removed,
whether a check ends, times out, fails to start or is stopped by quitting.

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
| `subscription_type` | plan: `max` → "Max", `pro` → "Pro", other → capitalised, null → none; a value that is not a short word (letters, at most two digits, spaces, up to 24 characters) → none |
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
reply → `exited`, or `signedOut` when its message mentions login, auth or
"unauthorized" (a home whose copied token went stale answers
`401 Unauthorized`, verified 2026-12-16).

An extra account (§2.1) runs the same exchange with `CODEX_HOME=<home>`
added to the environment; the default source runs without it. Verified
2026-12-16 with 0.177.4: the same answer format, the plan of the other
login. A home that is not an existing folder → `accountMissing`
("Account folder not found. Check it in Settings."), and the CLI is not
started, so a removed folder never falls back to the default login.

From `result.rateLimits`:

| Field | Use |
|---|---|
| `planType` | plan, capitalised (`team` → "Team"); same filter as Claude's plan |
| `primary`, `secondary` `{usedPercent, windowDurationMins, resetsAt}` | one window each; `remaining = (100 - usedPercent)/100`; `resetsAt` is Unix seconds |

Window kind by `windowDurationMins`: 300 → session, 10080 → weekly, anything
else → other with the label from §5.2. A null `primary`/`secondary` is left
out. `rateLimitsByLimitId`, credits and reset credits are ignored.

### 3.4 Gemini — Antigravity `agy usage`

```
agy --version
agy usage --json
```

stdin `/dev/null`, one timeout of 60 s for both. Measured with 1.5.30: ~2 s,
`num_turns 0`, `usage.total_tokens 0`, the same JSON as the headless
`agy -p /usage --output-format json` used before.

**Why this call.** `agy usage` arrived in 1.5.22 to "check account quota
from the command line without starting a conversation". It takes no prompt,
so unlike `-p /usage` it cannot turn into a model turn when slash commands
are off, and a run that hangs (a network stall, a Mac that falls asleep in
the middle) proves nothing worse than a missing answer. So:

1. Version: `agy --version` must print a version of 1.5.22 or later. An
   older or unreadable version → `outdated`, and `agy usage` is not run: an
   older CLI might take the word as a prompt. There is no fallback to `-p`.
2. Post-check, whenever stdout is a JSON object and before the exit code is
   considered: the answer must have numeric `num_turns == 0` and
   `usage.total_tokens == 0`. Missing, null or non-numeric counters do not
   confirm it → `guardTripped`. An answer with `status != "SUCCESS"` that
   confirms both counters is an ordinary error (below), not a trip: the CLI
   sends it without `command` when sign-in or the quota request fails. A
   `SUCCESS` answer must also have `command.name == "usage"`, otherwise
   `guardTripped`.
3. No answer within the timeout → `timedOut`; stdout over the cap or a clean
   exit whose stdout is not JSON → `malformed`. Neither pauses.

No `AGY_CLI_FORCE_FILE_TOKEN_STORAGE`: with it the CLI stopped signing in
(2026-12-02) while the keychain token kept working, so WaneBar leaves the
token store to the CLI's default.

A tripped guard pauses that provider (Claude's cost check too): it is not
started again, by the app or the `wane` CLI, until the owner resumes it in
Settings or with `wane --resume <provider>`, which writes nothing when the
provider is not paused. The pause is stored in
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

### 3.7 Anthropic API — what is left of the plan's monthly credit

Claude plans can come with a monthly API credit ($100 on Max). No endpoint
for its balance was found (2026-12-28), so WaneBar works it out: the credit
minus the organization's API cost since the cycle began.

```
ANTHROPIC_CONFIG_DIR=~/Library/Application Support/WaneBar/ant \
  ant beta:organization:analytics:cost list --starting-at <cycle start> --format raw
```

- The official Anthropic CLI, stdin `/dev/null`, timeout 20 s. It reads a
  report and calls no model.
- Sign-in: the owner runs `ant auth login --scope org:admin` once with the same
  `ANTHROPIC_CONFIG_DIR` (Settings shows the command), so Claude Code and the
  SDKs never pick this sign-in up. WaneBar never opens the folder. The sign-in
  expires and is then repeated.
- The credit in US dollars and its renewal day (1–31) are the owner's input, in
  `credit.json`: `{"usd":100,"day":15}`. Missing or invalid → `notConfigured`,
  the CLI is not started. A cycle runs from midnight UTC of one renewal day to
  the next; a shorter month renews on its last day.

| Field | Use |
|---|---|
| `data[].cost.{currency, amount}` | sum of `amount`, a decimal string in **cents**; a currency other than USD, a missing or negative amount → `malformed` |
| `data_refreshed_at` | `balance.asOf`; missing, or not after the cycle start → `noWindows`: an empty answer alone does not prove that nothing was spent |
| `has_more == true` | `malformed`: a part of the cost is not the cost |

One monthly window: `remaining = max(0, credit − cost) / credit`, reset at the
end of the cycle with `dayOnly`, since the hour is unknown. Everything else
is ignored. Non-zero exit → `signedOut` when stderr mentions login,
authentication or a missing permission, otherwise `exited`.

An individual Console account has no cost reports: with a valid `org:admin`
sign-in the CLI answers `404 Not Found` (`not_found_error`; seen live
2026-12-28, `ant` 2.24.0) → `noOrganization`. The owner checks organization settings
at `https://platform.claude.com/settings/organization`.

It is an estimate and is labelled so, with the age of the data: Anthropic
updates the cost usually within 4 hours, sometimes 24. Cost that the credit
does not cover is subtracted too. Checked with `ant` 2.24.0
against a live report on 2026-12-29: the estimate matched the Console balance.

### 3.8 Krea — compute units over MCP

Krea has no CLI, and its API key reports only a separate dollar balance. With
the owner's approval (2026-12-28) WaneBar signs in by itself:

1. Connect, in Settings: register a public client (`…/oauth/clients/register`),
   listen on `127.0.0.1` at a free port, open the browser at Krea's sign-in
   (authorization code, PKCE S256, random `state`), exchange the code. A
   request with another path or `state` gets a 404 and changes nothing. No
   answer in 5 minutes ends it.
2. The login (client id, tokens, expiry) is one Keychain item, service `wane`,
   account `krea`, written through the stdin of `/usr/bin/security -i` and
   read back. Like the Venice key it can be read by any program of this user.
   If it exceeds the 4 KB line of `security -i`, it is kept without the access
   token. Disconnect deletes it.
3. A check, 25 s in all (plus up to 6 s to save a renewed login, tried twice,
   since Krea may accept a refresh token only once): renew the access token if it expires within a minute or
   was refused (once), then `POST https://api.krea.ai/mcp`: `initialize`,
   `notifications/initialized`, `tools/call` of `get_balance`. JSON and
   event-stream answers are both read, a stream only up to the reply. No other tool is ever called, although
   Krea's login has no narrower scope.

From the tool's `structuredContent`, or its first text as JSON:

| Field | Use |
|---|---|
| `plan.name` | plan; same filter as Claude's plan |
| `plan.monthly_compute_units`, `compute_units.plan` | monthly window, `remaining = plan / monthly`; no monthly amount or plan units above total → show only the total |
| `compute_units.total` | `units`, purchased ones included; missing or negative → `malformed` |
| `compute_units.plan` | also `planUnits`, when there is a monthly window |
| `balance_visible == false` | `noWindows` |

Krea does not report when units renew. An optional day (1–31) in
`krea-renewal.json` supplies the same UTC cycle as §3.7, including the last
day of shorter months. A monthly window then has a date-only estimated
reset, pace tick and alerts (§7). CLI and notifications label the estimate.
A missing or invalid day means no reset, pace or alerts.
No login, or a refused one → `signedOut`; no answer →
`timedOut`; another HTTP status or a tool error → `exited`.

## 4. Refresh

- One refresh asks the enabled providers concurrently, and the sources of
  one provider in turn (§2.1). A source removed from `accounts.json` loses
  its state, its late answer is dropped, and its reading leaves
  `state.json` on the next write. Default interval
  5 min (setting: 2, 5, 10, 15 min).
- Also refresh: at launch, on wake from sleep, on ⌘R or the refresh button,
  and when the popover opens and the last attempt is older than 60 s.
  Turning a source on asks only that source; Resume asks only the sources of
  that provider.
- On quit, in-flight children are terminated (§1.3) before exit.
- A failure keeps `lastGood` and sets `error`. Retry that source after 1,
  2, then 5 min, then at the normal interval.
- `lastGood` of each source (keyed by its raw `SourceID`, so the default
  sources keep the keys of earlier builds) and the notification ledger (§7) persist in
  `~/Library/Application Support/WaneBar/state.json`, so the bar is never blank
  after a relaunch. Pauses are mirrored in `state.json.pauses` under the same lock. Loading takes the union so a damaged cache cannot lift a mirrored pause. A corrupt cache is replaced on save; a field that cannot
  be read (another build, an unknown provider) is dropped on its own, so a
  pause is never lost with it. The app and the
  CLI change it only under an exclusive lock on `state.lock` next to it
  (read, merge, write), so neither loses the other's pauses or ledger keys.
  Every write drops old ledger keys (§7).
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
  else, within the current Monday-to-Sunday week, "Wed 2:45 am"; after this
  week's Sunday the date: "Jan 3 12:00 am". Past → "Resetting…". The CLI and notifications
  prefix it: "Resets in 1h 48m", "Resets today 6:29 am". The row tooltip
  always gives the clock time.
- A `dayOnly` reset is always the date alone, "Jan 22": no hour, no countdown.
- Compute units: "9,100", whole units rounded down.
- Money: "$12.34", whole cents rounded down, so a balance never shows
  more than it is.
- Window labels: session "5h", weekly "Week", monthly "Month", other by
  duration ("30d", "24h").
- "Updated 2m ago" from the newest `fetchedAt`; "Updated just now" under 60 s;
  "Update time unknown" (and the stale pill "Age unknown") when it is more than
  a minute in the future.
- Stale block tag: "47m old" / "3h old".

### 5.3 Levels

`low` when `remaining <= 0.20 + 1e-6`, `critical` when `<= 0.05 + 1e-6`; the
same comparison for every threshold. Colour appears only in the popover:
amber for low, red for critical, on the fill and the value.

## 6. Interface

### 6.1 Menu bar (variant A · Gauges)

- A template `NSImage`, 18 × 16 pt, four 3 pt vertical bars at x = 0, 5,
  10, 15 (radius 1.25, track 24% alpha, fill clipped to the track), in fixed
  order Claude · Codex · Gemini · OpenCode. Anthropic API, Krea
  and Venice have no bar. Each bar: a track at 24% alpha and a fill at full
  alpha whose height is `tightest(reading).remaining` of that provider.
  Minimum visible fill 1.5 pt when remaining > 0.
- A provider with several enabled sources (§2.1) still has one bar: the
  least `tightest.remaining` among the sources with a reading, since the
  question it answers is "is anything running low?". The bar is drawn as
  stale when any of those sources is stale or has no reading yet.
- 0% left: the full track, no fill. No reading at all, or disabled: no
  track, only a 1.5 pt stub at the bottom at 24% alpha, so "empty" and
  "unknown" look different. Stale reading: the fill at 50% alpha.
- No number next to the glyph: one percentage cannot say whose limit it is,
  and the bars already show which provider is low. Exact values are in the
  popover; the accessibility label speaks them.
- No colour, ever.
- The opt-in providers are spoken only once they have a reading.
- Accessibility label: "WaneBar: Claude 94%, Codex 58%, Gemini 18%, OpenCode
  82% left, Venice $25.00". With several sources each is named: "Codex Work
  4%, Codex Personal 99%".

### 6.2 Popover

`MenuBarExtra` with `.window` style, width 330 pt. Every surface and text
colour is opaque and set per scheme (background #1E1E1E / #FFFFFF, card
#29292B / #F5F5F7, track #3D3D40 / #E1E1E6, healthy fill #B4B4BC /
#74747D, secondary text #B8B8C0 / #585860): the translucent material and
semi-transparent or vibrant fills let the desktop show through, washing
the popover out over a light desktop and muddying it over a dark one. As in the mockup:

- Header: "WaneBar" 12 pt medium secondary, "Updated 2m ago" 11 pt tertiary. Refreshing and incomplete data take precedence over the timestamp. Only the cards scroll when space runs out.
- One card per enabled source, titled with its name (§2.1) (radius 9 continuous, fill primary at 5%
  dark / 3.5% light, 0.5 pt border at 9% / 6%, 11 × 8 pt padding, 8 pt
  apart, 10 pt from the popover edge; no dividers): colour dot (7 pt,
  centred; OpenCode #32ADE6, Anthropic API #C2A182, Krea #E26D9F, Venice
  neutral #8E8E93), name, plan, and a
  "Low" pill when its tightest window is low. Header 18 pt, rows 21 pt high,
  2 pt apart. Before the first result, show Waiting or Checking… in the header.
- A window row is one line on a 286 pt grid: label (38) · bar (flexible)
  · reset day and time (110, right-aligned, 11 pt, §5.2) · percent (40),
  6 pt gaps. Healthy values use the fill above (stronger with Increased Contrast) on a 6 pt track, percent 12 pt medium at 82%.
  Low and critical: full-colour fill and 12.5 pt semibold value (low text
  #A85B00 in light mode for contrast). The pace tick (§5.1) is a 1.5 × 9 pt
  capsule at 85% primary in a 3.5 pt gap cut through track and fill.
  No sub-line and no compact mode.
- Venice: a value row, "USD · Balance · $25.00" (caption 11 pt, amount 12 pt
  medium like a healthy percent, right-aligned), no track; a second "DIEM · Daily allowance" row only when
  DIEM is not 0.
- Anthropic API: the month row, then "USD · Estimate · 3h old · $72.40".
  Krea shows "5,400 units" in the reset column until a day is set. With a
  day, show "≈ Jan 5" there and "Units · Monthly plan · 5,400" below.
  Show "Extra · Additional units · 250" only when other units are left. Without a monthly amount: "Units · Compute units · 9,100".
- Motion: bars and numbers ease to new values (snappy 0.3 s, numeric text
  transition); the refresh icon spins while a refresh runs. With Reduce
  Motion none of it moves and the icon dims instead.
- Stale readings dim to 92% with an age pill. Timeouts and CLI exits show a
  neutral retry countdown, then “Retrying…” during the check. Hover or open
  Settings for the full message. A safety pause appears in red. Messages:
  - `notInstalled`: "<CLI> not found."
  - `signedOut`: "Sign in again using <CLI>." (Gemini uses "Run agy to sign in again.")
  - `timedOut`: "<provider> timed out."
  - `exited` / `malformed`: "<CLI> returned an error." / "<CLI> returned
    something WaneBar cannot read."
  - `noWindows`: "<CLI> reported no limits."
  - `notConfigured`: "Set the monthly credit in Settings."
  - `noOrganization`: "Check access to cost reports."
  - Anthropic API: `notInstalled` "The Anthropic CLI (ant) not found.",
    `signedOut` "Sign in to the Anthropic CLI. Settings has the command.",
    `noWindows` "No cost data for this cycle yet."
  - Krea: `signedOut` "Connect Krea in Settings.", `noWindows` "This Krea
    workspace hides its balance."
  - `accountMissing`: "Account folder not found. Check it in Settings."
  - `outdated`: "<CLI> is too old to report quota. Update it to 1.5.22 or
    later."
  - `guardTripped`: "Paused: <CLI> may have used the model for a quota
    check. Choose Resume in Settings."
- An error the owner can fix from here has one grey button at the right of its
  message: "Console" opens the Console page for `noOrganization`, "Open" opens
  Settings when the message points there. In Settings the same errors say what
  is missing ("Not connected.").
- Selecting Settings activates the app so the window opens in front.
- Footer: refresh button (spins while a refresh runs) and a gear menu:
  Launch at login ✓, Settings… (⌘,), Quit WaneBar (⌘Q).
- Hover on a ticked bar shows "Even spend would leave 43% now."; on the
  reset column, "Resets Sun 8:00 am".

### 6.3 Settings window

On first launch, preselect installed CLIs without running them. The user
can change the selection, rescan and enable alerts or launch at login before
starting checks. Anthropic API, Krea and Venice are opt-in. On an existing
installation an opt-in provider that arrives with an update starts switched
off (`introducedProviders` in `UserDefaults` lists the ones it has met).
Finishing setup writes the marker `onboardingCompleted` to `UserDefaults`; with
it, setup is not shown again. An installation without the marker counts as
existing, keeps its configuration and gets the marker on launch if it has
something the `wane` CLI does not write: saved preferences, `accounts.json`, or
readings or ledger keys in `state.json`. A `state.json` or a pause alone, which
the CLI can create before the app's first launch, does not skip setup.
Changing the interval reschedules normal checks and preserves active retry delays.

Providers shows a switch per source, the available plan and any error.
Paused providers have a Resume button. “Add account…” asks for a provider,
profile folder (hidden folders visible) and label. With multiple accounts, the pencil opens
the label and home folder for each login. Removing an extra account requires
confirmation. Krea has Connect…, Cancel while the browser is open, and
Disconnect. Its Monthly renewal day picker saves immediately. Not set clears
the estimate. Changing it refreshes only Krea with a silent baseline.
Anthropic API has Set up…: the credit and its renewal day, then three
steps: the Console organization, the `ant` CLI, the sign-in command. Saving or connecting turns the provider on and asks it again; an
answer already under way is dropped, and the new one is a baseline (§7). General controls the refresh interval, low limit alerts (20%
and 5% / 5% only / Off) and launch at login (`SMAppService.mainApp`).
When alerts are enabled but macOS denies permission, show a link to System
Settings below the picker. Recheck on opening Settings and returning to the app.

## 7. Notifications

`UNUserNotificationCenter`. Permission is requested when notifications are
enabled during setup or later in Settings.

The first reading of a source, after install or after it is turned on, is
only a baseline: nothing fires, and the thresholds a window is already under
are recorded as known for its cycle (`…/<threshold>/baseline`), so the next
refresh stays silent too. After a relaunch the reading in `state.json` counts
as the previous one. With alerts off no baseline is recorded: turning them on
announces what is low at the next refresh. The first launch after an update
from a build that kept no baselines records one from the stored readings, once
(`ledger.hasBaselines`), so the update itself announces nothing old.

- Low: a window is at or below a threshold, its cycle is known and has not
  ended (`resetsAt` is ahead), and this cycle has no ledger key for that
  threshold. The previous value does not matter: a window that reset and ran
  low again while the Mac slept (90% → 15%) still alerts. Windows are matched by identity, and
  by order when one reading has several windows with the same identity. If the window is under several thresholds, one notification for
  the lowest; all of them are recorded. A reset time that moves before the
  cycle has ended is the same cycle, for alerts sent, alerts being delivered
  and baselines alike: a CLI that shifts `resetsAt` must not repeat alerts.
  A window seen above the threshold with a later reset did reset early; this
  is recorded (`…/<threshold>/over`) and the next low alerts again. Title "Gemini weekly at
  18%" (with the source name: "Codex Personal weekly at 4%"), body "Resets Thu 8:00 am." (§5.2).
- Back: the cycle changed (new `resetsAt` later than the old one), the old
  cycle had an alert, and `remaining` is higher than before and above every
  threshold. A window already low again gets only the low notification.
  Title "Codex 5h window is back", body "<actual>% now. It was at 4% before
  the reset."
- Ledger key `windowIdentity/cycle/threshold` (or `/back`); each key fires
  once. A key is written only after `add(_:)` succeeds. A notification that
  failed is sent again at the next reading of that source until its window
  resets; while one is being delivered, it is not sent a second time.
  A failed "back" is remembered only until WaneBar quits.
- Keys are dropped after 8 days, monthly ones after 32, but never earlier
  than 8 days after their cycle ends.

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
`--install` stages and verifies the new bundle before stopping WaneBar. A rejected launch restores the previous copy. Legacy `Wane.app` is left untouched.

The `wane` CLI: `wane` prints one line per window
(`Codex  Week  58%  resets Fri 10:20 pm`; Venice: `Venice  USD  $25.00  balance`; Anthropic API:
`Anthropic API  USD  $72.39  estimate · 4h old`; Krea: `Krea  Units  9,100  compute units`);
`wane --json` prints the readings and error codes as JSON (errors keyed by
raw `SourceID`; an extra account's reading has `account`, and a `labels`
map from raw `SourceID` to name appears only when extra accounts exist).
With extra accounts each line is named: `Codex Personal  Week  99%  ...`.
The CLI reads `accounts.json` for its sources;
`wane --resume <provider>` lifts a guard pause, or says the provider is not
paused. Exit 0 if at least one
provider answered. Ctrl-C kills the CLIs' process groups at once.

## 9. Later, not in plan 1

- Codex free rate-limit reset credits (`rateLimitResetCredits`).
- Claude per-model weekly limits (`rate_limits.limits[]` with `scope`) and
  the Antigravity "Claude and GPT models" group, if they ever matter.
