# Plan 2 — Several accounts of one provider

> Execute task by task, in order. Tick each `- [ ]` step as you finish it;
> this file is the progress record. Read [AGENTS.md](../../AGENTS.md) first.

**Goal:** the owner has two Codex subscriptions (work and personal). WaneBar
shows both: one popover card per account, and the Codex bar of the glyph
shows the least left across them (owner's choice of 2026-12-16: glyph
variant A, popover variant P1).

**Architecture:** a reading belongs to a *source*: a provider plus an
optional local account id (`nil` = the CLI's default home). State, refresh,
errors, staleness, the notification ledger and the CLI are keyed by source;
pauses and the cross-process lock stay per provider. Extra accounts live in
`accounts.json` in the support folder, written by Settings and read by the
app and the `wane` CLI. Only Codex takes extra accounts, through
`CODEX_HOME`.

**Verified before planning (2026-12-16, Codex CLI 0.177.4):** the §3.3
exchange with `CODEX_HOME` set to a second signed-in home answers `planType
"plus"`; without it, `"team"`. A home with a stale copied `auth.json`
answers the read with an error whose message contains `401 Unauthorized`.

**Spec:** [docs/SPEC.md](../SPEC.md), sections marked "accounts".

## Global constraints

- Plan 1's constraints hold: injected clock, no real CLIs or the owner's
  homes in tests, fake executables for providers.
- The default source of every provider keeps its old key (`codex`), so an
  old `state.json`, ledger and `disabledProviders` carry over unchanged.
- No account identifier from a CLI is read: the account id is local and
  random, the label is the owner's, checked against a fixed pattern.

## Review focus

1. An old `state.json` (keys `codex`, ledger `codex/weekly/10080/...`)
   loads into the default Codex source; no notification fires twice after
   the upgrade. [Task 3]
2. Two Codex sources with the same windows and cycles: separate ledger
   keys, separate errors and retries; one failing never blanks the other.
   [Tasks 3, 4]
3. `accounts.json` missing, corrupt, with a duplicate id, a bad label (an
   email), an unknown provider, a home equal to the default home, or a home
   that was deleted: no crash, the bad entry is dropped or reported, and
   nothing falls back silently to the default account. [Tasks 2, 4]
4. The glyph: one account at 4% and one at 99% shows 4%; one unknown or
   stale dims the bar; none known shows the stub. [Task 5]
5. An account removed while its fetch runs: its late answer is dropped and
   its reading leaves `state.json`. [Tasks 3, 7]
6. Nothing in `accounts.json`, `state.json`, `wane --json` or a
   notification contains an account id, email or raw CLI output from the
   CLI. [Tasks 2, 6]

## Tasks

### Task 1 — Spec

- [x] SPEC §1 rule 4, §2, §3.1, §3.3, §4, §6.1–6.3, §7, §8: sources,
  `accounts.json`, `CODEX_HOME`, the glyph rule, card per account, Settings,
  ledger identity, CLI lines and `--json`.

### Task 2 — Accounts configuration

- [x] `Account { id, provider, label, home }` and `Accounts { defaultLabels,
  extra }` in `WaneCore`, load and save as `accounts.json` next to
  `state.json`. Lenient load: bad entries dropped one by one.
- [x] Label rule: 1–16 letters, digits or spaces, starting with a letter or
  digit. Id: 8 lowercase hex characters, made locally.
- [x] `sources` in display order (provider order, default first, extras in
  file order); `name(source)`: "Codex" while the provider has one source,
  "Codex Personal" (or "Codex" + default label) once it has more.
- [x] `add(provider, home, label)` rejects a folder already used (the same
  path after resolving `~` and symlinks, the default home included) and a
  label already used by that provider.
- [x] Tests: Review focus 3 and 6 for the file; ordering; naming; add/remove.

### Task 3 — Sources as keys

- [x] `SourceID { provider, account? }`, raw value `codex` or
  `codex:<id>`, Codable as that string, with static members for the default
  sources.
- [x] `Reading.account` (absent = default); `Window.identity(source)`;
  ledger titles take the source name.
- [x] `PersistedState.lastGood`, `UsageStore.states`, `refreshing`,
  `enabled`, `isStale`, `Snapshot.errors` keyed by source. Pauses stay per
  provider.
- [x] Sources of one provider are asked one after another inside a refresh
  (each with its own timeout); providers still run concurrently.
- [x] `UsageStore.setProviders` for a changed account list: a removed
  source's state is dropped, its late answer ignored, its reading removed
  from `state.json` on the next save.
- [x] Tests: Review focus 1, 2, 5.

### Task 4 — Codex account

- [x] `CodexProvider(account:)` sets `CODEX_HOME` to the account's folder
  and tags the reading with the account id. A folder that does not exist →
  new `FetchError.accountMissing`, no CLI started.
- [x] "Unauthorized" in the CLI's error counts as signed out.
- [x] Tests with the fake codex: the environment carries `CODEX_HOME` only
  for an extra account; missing folder; 401 → `signedOut`.

### Task 5 — Menu bar

- [x] `MenuBarModel`: a provider's bar is the least `tightest` across its
  enabled sources; dimmed when any of them is stale or has no reading while
  another has one. Accessibility names each source.
- [x] Tests: Review focus 4.

### Task 6 — CLI

- [x] `wane` prints every source, named; `wane --json` adds
  `readings[].account` and a `labels` map only when extra accounts exist.
  The CLI builds its providers from `accounts.json`.
- [x] Tests: lines and JSON for two Codex sources; one-source output
  unchanged.

### Task 7 — App

- [x] Popover: one card per enabled source, titled with its name.
- [x] Settings: under Codex, a row per account with a switch, its folder,
  a label field and Remove; "Add Codex account…" opens a folder picker
  (hidden folders shown). A label field for the default account appears
  once there are two.
- [x] Sample scene 5 with two Codex accounts; render it light and dark with
  `WANE_SAMPLE=1 WANE_RENDER` and compare with the approved mockup.
- [x] `swift build`, `swift test`.

**Codex review gate 1** (Tasks 1–7). Done 2026-12-16: [docs/reviews/plan2-gate-1.md](../reviews/plan2-gate-1.md), 4 fixed, 2 rejected.

### Task 8 — Live check

- [x] `Scripts/bundle.sh --install`, add the second Codex home in
  Settings, see both cards; `wane` prints both.
  2026-12-16: the account was added by writing `accounts.json` in the
  Settings format, not through the folder picker. `wane` printed Codex Work
  (Team) and Codex Personal (Plus); the installed app saved both readings to
  `state.json` one second apart. The popover itself and the Settings rows
  were seen only in the sample render (scene 5), not on screen.
