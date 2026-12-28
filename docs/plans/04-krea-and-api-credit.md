# Plan 4 — Krea compute units and the Anthropic API credit

> Execute task by task, in order. Tick each `- [ ]` step as you finish it;
> this file is the progress record. Read [AGENTS.md](../../AGENTS.md) first.

**Goal:** two more cards. Krea: how much of the plan's monthly compute units
is left. Anthropic API: how much is left of the monthly API credit that comes
with a Claude Max, Ultra or Team plan ($100 on Max).

**Owner's decisions (2026-12-28):**

- Krea has no CLI, and its API key reports only a separate dollar balance.
  WaneBar gets its own OAuth login at Krea and calls one MCP tool,
  `get_balance`. A second exception to SPEC §1 rules 1 and 2.
- Anthropic: through the official `ant` CLI, with its own sign-in kept apart
  from every other Anthropic tool. No Admin API key.

**Verified before planning (2026-12-28):**

- `get_balance` over OAuth answers `{"plan":{"name","monthly_compute_units",
  …},"compute_units":{"total","plan","purchased","free"}}`. No reset date.
- `POST https://www.krea.ai/auth/v1/oauth/clients/register` accepts a public
  client with a loopback redirect (201, `token_endpoint_auth_method: none`).
- No Anthropic endpoint for the credit balance was found (the docs send
  people to the Console). `GET /v1/organizations/analytics/cost` reports the
  cost, usually within 4 hours, sometimes 24.
- `ant` 2.24.0 against a local mock: `ant beta:organization:analytics:cost
  list --starting-at <t> --format raw` prints the whole answer, including
  `data_refreshed_at`; errors go to stderr with exit 1; without a login it
  says "You aren't logged in".
- `security -i` cuts a line at about 4 KB, so a longer secret is refused
  instead of stored damaged.

**Architecture:** both are ordinary `UsageProvider`s with one `monthly`
window, so the bar, "Low" pill, staleness and alerts work as they do now.
`Balance.asOf` marks an estimate and its age; `Reading.units` holds Krea's
units. They have no bar in the glyph, like Venice.

**Spec:** [docs/SPEC.md](../SPEC.md) §1, §2, §3.7, §3.8, §6.

## Review focus

1. The credit cycle: renewal on the 31st, February, the turn of the year,
   the first hour of a cycle. [Task 2]
2. `data: []` with and without `data_refreshed_at`; cost above the credit;
   an amount that is not a number. Never "100% left" without data. [Task 2]
3. Krea: expired access token, a refresh token that was revoked, an answer as
   JSON or as an event stream, hidden balance, a plan without a monthly
   amount, purchased units on top of the plan. [Task 3]
4. The login callback: wrong `state`, another path, a denied request, no
   answer, a second click on Connect. [Task 4]
5. No token on a command line, in `state.json`, `wane --json` or a message.
   [Tasks 3, 4]
6. An existing install does not get two error cards after the update.
   [Task 5]

## Tasks

### Task 1 — Spec
- [x] SPEC §1 (rules 1, 2, 4), §2, §3.7, §3.8, §6, §8; PRODUCT.

### Task 2 — Anthropic API credit in the core
- [x] `CreditPlan` (amount, renewal day, cycle), stored in `credit.json`.
- [x] `AnthropicParser`, `AnthropicProvider`.

### Task 3 — Krea in the core
- [x] `KreaKeychain`, `KreaParser`, `KreaProvider` with token refresh.

### Task 4 — Krea login
- [x] Loopback callback, PKCE, client registration, code exchange.

### Task 5 — Text, CLI and setup
- [x] `wane` lines and help, spoken label, messages.
- [x] New providers start switched off on an existing install.

### Task 6 — Interface
- [x] Cards, Settings (Connect Krea, API credit sheet), setup window, samples.
- [x] README, setup notes, changelog.

### Task 7 — Review and check
- [x] **Codex review gate**, `docs/reviews/plan4-gate-1.md`.
- [ ] Both sources read live on the owner's Mac. Krea: yes, 2026-12-28.
  Anthropic: the sign-in works, but the owner's Console account is an individual
  one and the cost report answers 404. Now shown as `noOrganization`; waits for
  the owner to set up an organization.
