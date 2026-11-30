# Wane

A macOS menu bar app for one person. It shows how much is left of three AI
coding subscriptions (Claude Code, Codex, Gemini through Antigravity) and
whether the weekly quota will last until it resets.

## Why

- Each provider reports its limits only inside its own CLI. Checking three of
  them by hand is the reason this exists.
- T3 Code 0.1.13 stopped showing Antigravity limits (pingdotgg/t3code#43026):
  Google warned that third-party calls to its internal quota API can get an
  account flagged.
- Existing trackers (CodexBar and others) read OAuth tokens and call private
  web endpoints. Wane asks only the official CLIs, the same way they answer
  their own `/usage` commands, and spends no tokens.

## What it answers, in order

1. At a glance, in the menu bar: is anything running low?
2. On click: how much is left in each window, when it resets, and whether the
   weekly window will last at the current pace.
3. Unprompted: a notification when a window crosses 20% and 5%, once per
   window, and when a window that was low resets.

## Not doing

- No usage history, charts, cost tracking or token counts.
- No providers beyond the three above.
- No network calls of its own, no telemetry, no reading credential files.
- No Dock icon, no window that stays open.

## Owner

Personal tool on one Mac (Apple Silicon, macOS 27, target macOS 14+).
English interface. May be published on GitHub later; nothing in it may
depend on the owner's name or account.
