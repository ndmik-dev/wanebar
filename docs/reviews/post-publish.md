# Post-publish review (2026-12-13)

Gemini was paused overnight: a refresh started `agy -p /usage` during a macOS DarkWake, the Mac fell asleep in the middle, the call timed out and fail-closed paused Gemini. The CLI log showed it never reached the slash command. Then a Codex review of the whole app.

0. Gemini paused after a hang across sleep. Fixed on the owner's decision: Gemini is asked through `agy usage --json` (1.5.22+), a subcommand that takes no prompt, after `agy --version` confirms it exists; a timeout is `timedOut` and does not pause; the post-check stays (SPEC §1.3a, §3.4).
1. `disableSlashCommands` was checked before the provider lock, so a change during the wait was missed. Fixed by 0: the settings file no longer matters.
2. One null in `paused` lifted every pause; one unknown provider in `lastGood` dropped every reading; a pause that could not be written was lifted on the next refresh. Fixed: each entry decodes on its own; unsaved pauses hold in the app and are written again on each refresh.
3. Ctrl-C in `wane` between `posix_spawn` and registration left the child running. Fixed: `killAll` waits up to a second for launches under way.
4. `--resume` during a `wane` run was undone when another guard tripped. Fixed: `wane` writes only the new trips. The app's re-insert right after the provider lock (milliseconds) is kept: it is the fallback when the lock-side write fails.
5. Children inherited the parent's ignored SIGTERM (and a blocked signal mask in tests), so `terminate` waited for SIGKILL. Fixed: children start with default SIGINT/SIGTERM/SIGHUP/SIGPIPE and an empty mask.
6. After the clock was set back, a future-dated reading on disk beat fresh ones and showed "Updated just now". Fixed: a reading more than a minute in the future loses the merge; the header says "Update time unknown", the pill "Age unknown".
7. "Window is back" was lost after switching from "20% and 5%" to "5% only". Fixed: any crossing of the old cycle counts. Rejected: a back notice after the reset time passed with a jittered `resetsAt` and more remaining, since the window has reset.
8. A plan slug like `org_westcoast` was shown as a plan. Fixed: `_` and `-` are no longer allowed in a plan name.
9. `bundle.sh --install` replaced the app and printed "installed" even when the old process had not quit. Fixed: it stops with an error.
