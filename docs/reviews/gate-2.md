# Gate 2 (Codex, tasks 8–10, 9ae3e26..caa3af5)

1. Guard pauses could be lost: the app loaded them once and overwrote `state.json`; an app trip was saved only after siblings finished. — fixed: the store re-reads pauses before each refresh, saves a trip at once, only ever adds pauses on save, and `resume` removes one from the file explicitly; tests `pauseWrittenByAnotherProcessIsHonouredAndKept`, `tripIsSavedBeforeSlowSiblingsFinish`.
2. App and CLI could query the same provider at once. — fixed: cross-process `flock` per provider in Application Support (SPEC §1.3); tests `secondHolderWaitsThenTimesOut`, `providerWaitsForAnotherProcessHoldingTheLock`.
3. Quit between `posix_spawn` and registration could leave a child. — fixed: launches are counted from before the spawn; `terminateAll` closes the registry, waits for launches in flight, then stops everything; test `closedRegistryRefusesLaunches`.
4. Corrupt cached readings (`remaining: 2`, `1e100`) reached the UI or trapped. — fixed: `Window` decoding goes through the same normalisation and plausibility checks; `percent` clamps; tests `corruptValuesAreNormalisedOnLoad`, `percentNeverTraps`.
5. Plan fields could carry an email or id into the UI and state. — fixed: plans must be a short word; test `identifierLikePlansAreDropped`.
6. Opening the popover jumped the retry backoff. — fixed: after a failure the popover waits for `nextAttempt`; test `popoverRespectsBackoff`.
7. `WANE_RENDER` wrote anywhere and saved Compact mode. — fixed: refuses paths outside `/tmp`/`$TMPDIR` (checked: exit 2 for a Desktop path); sample mode never writes preferences.
8. Launch-at-login toggle went stale after changes in System Settings. — fixed: status re-read when the popover or Settings opens; `requiresApproval` explained. No automated test (needs the real login item service).
