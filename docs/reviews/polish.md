# Polish review (Codex, after the owner tried the installed app, 03e961b)

Owner feedback: the "13%" next to the bars does not say whose limit it is; amber run-out lines are truncated.

1. Pause could be lost or bypassed between app and CLI (a request waiting on the provider lock started after a trip; the app re-added a pause the CLI had lifted). — fixed: the provider checks the recorded pause and records a trip while holding its lock; `state.json` is the one record of pauses and the app mirrors it; tests `pauseRecordedElsewhereStopsTheCallUnderTheLock`, `trippedGuardIsRecordedBeforeTheLockIsReleased`, `resumeFromTheCLIIsNotUndoneByTheApp`.
2. Truncated run-out lines. — fixed: "Runs out ~Wed 4:10 pm · resets Fri" and sub-lines wrap instead of truncating; test checks the length.
3. Remove the menu bar number, its setting and `NumberRule`. — done: SPEC §6.1, mockup and Settings updated.
4. Ctrl-C could miss a child between spawn and registration; temp directories stayed. — fixed: a child registered after shutdown began is killed at once; `killAll` removes working directories; test `childRegisteredAfterShutdownBeganIsKilled`.
5. Bars did not dim on time when nothing else changed. — fixed: staleness uses the app's observed clock; test `staleUsesTheGivenClock`.
6. Final checks of the installed build (two runs at once, notification after reinstall, an hour with sleep/wake). — partly: two `wane` runs alongside the app checked earlier; the hour run stays open in the plan.
7. One pace verdict per row for text, colour and tick; one rounding for run-out times in UI and notifications. — done.
8. Dead code: `ProviderState.errorAt`, `UsageStore.shutdown()` removed; `Snapshot.fetch` without pauses is internal. `JSON.plausible` and `RenderSamples` stay (both in use).
