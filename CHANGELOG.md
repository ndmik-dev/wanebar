# Changelog

## Unreleased

## [0.4.0](https://github.com/ndmik-dev/wanebar/releases/tag/v0.4.0) · 2026-12-28

- See what is left of your Claude plan's monthly API credit, estimated from Anthropic's cost report.
- Track Krea compute units. Set the monthly renewal day to see the estimated refill date, pace and low alerts.
- See first-check status in each card header and manage additional logins in a redesigned account sheet.

## [0.3.2](https://github.com/ndmik-dev/wanebar/releases/tag/v0.3.2) · 2026-12-25

- OpenCode checks run in one folder, so WaneBar no longer adds a project to OpenCode's list every few minutes.
- Get a low limit alert when a limit reset and ran low again while your Mac slept. Each threshold still alerts once per reset.
- An alert that macOS failed to deliver is sent again at the next check.
- First-launch setup comes back until you finish it, even if you ran `wane` first.
- `wane --resume` tells you when a provider is not paused.

## [0.3.1](https://github.com/ndmik-dev/wanebar/releases/tag/v0.3.1) · 2026-12-19

- The refresh arrow now spins steadily around a fixed centre and fades back to its resting position.

## [0.3.0](https://github.com/ndmik-dev/wanebar/releases/tag/v0.3.0) · 2026-12-19

- Choose providers, alerts and launch at login before the first check. Existing installs keep their settings.
- Track separate Claude Code, Codex and OpenCode Go profiles. Adding a login keeps safety pauses in place.
- Install the app and CLI from the [Homebrew tap](https://github.com/ndmik-dev/homebrew-tap).
- Read clearer stale limits and English recovery messages.

## [0.2.2](https://github.com/ndmik-dev/wanebar/releases/tag/v0.2.2) · 2026-12-17

- Settings now warns you when macOS blocks low limit alerts. Open System Settings from the warning to allow notifications.
- Added regression tests for wake from sleep, network recovery and signing back in.

## [0.2.1](https://github.com/ndmik-dev/wanebar/releases/tag/v0.2.1) · 2026-12-16

- See plans and provider status together in Settings. Edit Codex labels with the pencil and confirm before removing an account.
- See a quiet retry countdown after a timeout or CLI exit. Hover for details or open Settings.
- Preview WaneBar in a six-second demo and find setup instructions directly in the README.

## [0.2.0](https://github.com/ndmik-dev/wanebar/releases/tag/v0.2.0) · 2026-12-16

- Track several Codex logins. Each gets a card and its own alerts.
- Start with the CLIs installed on this Mac. Venice is optional.
- See dates for resets beyond this week and a warning when readings are incomplete.
- Keep the refresh controls in reach on smaller screens and bring Settings to the front.
- Apply interval changes immediately and keep provider pauses across cache corruption.
- Verify app updates before replacing the installed copy and restore it if launch fails.

## [0.1.0](https://github.com/ndmik-dev/wanebar/releases/tag/v0.1.0)

First public source release with four menu bar gauges, reset alerts, Venice balance and the wane CLI.
