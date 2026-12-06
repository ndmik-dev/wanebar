# Gate 4 — OpenCode, Venice, one-line rows (Codex, 2026-12-06)

1. Ctrl-C between `posix_spawn` and registry add can leave a child — rejected here: pre-existing in ChildProcess/main.swift, not part of this change; kept open.
2. Venice `URLSession` follows redirects, a second request — fixed: `NoRedirects` delegate, the 3xx is the answer (`exited`).
3. 1 MB cap checked after the whole body is in memory; oversize became `timedOut` — fixed: streamed with the cap, status kept.
4. Monthly "back" notification lost when the ledger drops keys after 8 days — fixed: monthly keys live 32 days.
5. OpenCode `data: []` read as signed out; `limited: true` with no percent dropped — fixed: `malformed`, and limited meters show 0%.
6. `$12.339999999` shows as `$12.34` — rejected: a 1e-9 dollar difference; the epsilon exists for float noise like 0.29 × 100.
7. Missing tests: Venice argv, key absent from JSON, old state.json without balance — fixed: tests added.
