# Gate 3 (Codex, tasks 11–13, 49a62df..8c9094a)

1. App and CLI each read-modify-wrote `state.json`; a pause or ledger keys could be lost between them. — fixed: `StateStore.update` reads, merges and writes under an exclusive `flock` on `state.lock`; the app merges (pauses only added, ledger keys unioned, newer readings win), the CLI and `resume` go through it too; test `concurrentUpdatesFromTwoWritersKeepBothChanges`.
2. Quit skipped `terminateAll` when no child was registered yet, bypassing the gate 2 launch counter. — fixed: quit always goes through `terminateAll`.
3. Two windows with the same identity were both matched to the first previous one (double notification, shared key). — fixed: identities get `#n` for repeats and windows match by identity and order; test `twoWindowsWithTheSameIdentityAreMatchedInOrder`.
4. Two missing `resetsAt` counted as one cycle; an ended cycle said "Resets in 1m". — fixed: crossings need a known cycle still ahead (SPEC §7); test `unknownOrPastResetIsNotACycle`.
5. Old ledger keys were pruned only after a new notification. — fixed: every state write prunes; test `updatePrunesOldLedgerKeys`.
6. The "Approve Wane…" note stayed after approval. — fixed: cleared when the status is no longer `requiresApproval`. No automated test (login item service).
Test gaps: the relaunch test now starts from a previous reading above the threshold with the ledger on disk (`ledgerOnDiskStopsARepeatAfterRelaunch`); delivery moved into `UsageStore.notifications(thresholds:deliver:)` so a failed `add` is tested (`failedDeliveryIsNotRecorded`).
