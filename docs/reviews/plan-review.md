# Plan review (Codex, before implementation, 2026-11-30)

Each finding, then what was done. Checks run by the author are noted.

1. Antigravity `/usage` becomes a model turn when slash commands are disabled
   (docs confirm; `--settings` precedence undocumented). — fixed: SPEC §3.4
   pre-check of both settings files, forced `disableSlashCommands:false`,
   post-check pauses Gemini on any turn or token. Checked: the T3 profile's
   settings has no such key today; the call with `--settings` works, 0 turns.
2. Raw CLI output could leak into UI and JSON. — fixed: fixed messages per
   error code (SPEC §1.5, §6.2).
3. Login-shell PATH fallback and inherited environment. — fixed: fixed
   candidate paths only, minimal environment (SPEC §3.1). Checked: all three
   calls answer with `env -i` plus the listed variables from an empty cwd.
4. Runner: concurrent stdout/stderr, capped buffers, process group, reaping,
   quit during refresh. — fixed: SPEC §1.3, plan Task 5 tests.
5. Codex handshake should wait for `initialize` before `initialized`; drop
   `jsonrpc`. — fixed: SPEC §3.3 steps.
6. Claude `--safe-mode`, wait for `i1`. — fixed: SPEC §3.2. Checked: works,
   cost 0.
7. `1 - 80/100` shows 19%; thresholds miss at 95% used. — fixed: integer
   conversion, epsilon on display and thresholds (SPEC §2, §5.2, §5.3).
   Checked: `int((1-0.8)*100) == 19` in Python.
8. ISO 8601 with and without fractions; no windows → unavailable. — fixed.
9. Pace/tick on stale, past, zero and fresh windows. — fixed: SPEC §5.1.
10. Zero and no-data look the same in the glyph; stale not shown. — fixed:
    stub for no data, 50% alpha for stale (SPEC §6.1).
11. Notifications: baseline, multi-threshold jumps, stable identity, reset
    confirmation, actual percent, write after scheduling. — fixed: SPEC §7.
12. Move installed-app checks (glyph, popover, SettingsLink, SMAppService,
    notifications after ad-hoc reinstall) to Task 1. — fixed: spike step.
13. Mockup extras (updated time in gear menu, forecast in tooltip). —
    fixed: removed from the mockup.
14. Defer `snap.sh` and `--json`. — partly: `snap.sh` replaced by a
    `WANE_SAMPLE=1` mode with manual captures; `--json` kept (small, and the
    CLI is the debugging tool).
