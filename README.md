# Wane

A macOS menu bar app that shows how much is left of the Claude Code, Codex
and Gemini (Antigravity) subscription limits, and whether the weekly quota
will last until it resets.

Three bars in the menu bar, one per provider, each as full as the tightest
window of that provider. A click shows every window with its reset time and
pace. Notifications at 20% and 5%, and when a low window resets.

## How it reads limits

Only through the official CLIs on this Mac, the way their own `/usage`
screens do, and without spending tokens:

| Provider | Call |
|---|---|
| Claude | `claude -p --input-format stream-json …` + control request `get_usage` |
| Codex | `codex app-server --stdio` + `account/rateLimits/read` |
| Gemini | T3 Code's Antigravity CLI: `antigravity -p /usage --output-format json` |

Wane makes no network requests itself and never reads tokens or credential
files. Antigravity is guarded: Wane does not call it when slash commands are
disabled in its settings, and pauses it if the CLI ever reports a model turn
or tokens for a quota check. See [docs/SPEC.md](docs/SPEC.md).

## Build and install

    swift build
    swift test
    Scripts/bundle.sh --install     # build/Wane.app → /Applications, ad-hoc signed

The `wane` CLI prints the same readings:

    swift run wane
    swift run wane --json
    swift run wane --resume gemini  # after a guard pause

macOS 14+, Apple Silicon. SwiftPM only, no Xcode project.
