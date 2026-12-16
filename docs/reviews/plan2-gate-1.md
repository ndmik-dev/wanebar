# Plan 2 — Codex review gate 1 (Tasks 1–7)

1. `accounts.json` loaded without checking folders: the default home, a symlink to it or a repeated folder showed one login twice — fixed: `Accounts.load` drops entries whose folder another source uses (`loadDropsFoldersAlreadyUsed`).
2. A failed write of `accounts.json` was ignored, so Settings showed a change that the CLI and the next launch would not see — fixed: Settings saves first and applies only what was saved, with the error shown (app code, no test target).
3. An account turned off or removed while the one before it was asked was still started, and its answer kept — fixed: a queued source starts only if still wanted, a late answer of a turned-off source is dropped (`accountTurnedOffInTheQueueIsNotStarted`).
4. The app reads `accounts.json` only at launch, so a hand edit is not picked up — rejected: only the app's Settings writes the file; a hand edit takes effect after a relaunch, now said in SPEC §2.1.
5. `401 Unauthorized` on `initialize` gives `exited`, not `signedOut` — rejected: `initialize` does not reach the server; the live 401 of 2026-12-16 came on the rate limits read, which maps to `signedOut`.
6. The migration test did not check that an announced crossing stays announced — fixed: the test uses the reading's own cycle and expects no event after the upgrade.
