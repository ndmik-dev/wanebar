<p align="center">
  <img src="docs/images/icon.png" width="112" height="112" alt="WaneBar icon: four vertical level bars on an off-white tile">
</p>

<h1 align="center">WaneBar</h1>

<p align="center">
  AI coding subscription limits, one glance from the macOS menu bar.
  <br>
  <sub>macOS 14+ · Swift 6 · MIT</sub>
  <br><br>
  <a href="https://github.com/ndmik-dev/wanebar/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/ndmik-dev/wanebar/actions/workflows/ci.yml/badge.svg"></a>
</p>

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/images/popover-light.png">
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/popover-dark.png">
    <img src="docs/images/popover-dark.png" width="330" alt="WaneBar popover showing Claude, Codex, Gemini and OpenCode limits and a Venice balance">
  </picture>
</p>

<p align="center">
  <sub>Claude Code · Codex · Gemini (Antigravity) · OpenCode Go · Venice</sub>
</p>

<br>

## At a glance

- **Menu bar.** Four slim vertical bars, one per subscription, each filled to its tightest window. No colour, no numbers: just whether something is running low.
- **Popover.** Every window on one line: what is left, when it resets (`in 1h 48m`, `Tomorrow 2:00 am`, `Wed 2:45 am`), and a pace tick showing where even spending would put you now. Fill left of the tick means you are spending faster.
- **Notifications.** An alert when a window drops to 20% and 5%, and when it comes back after a reset.

## Sources

Other trackers read OAuth tokens and call private endpoints. WaneBar asks only the official CLIs, the same way their own `/usage` screens do, and spends no tokens.

| Provider | Source |
|---|---|
| Claude Code | `claude` control request `get_usage` |
| Codex | `codex app-server` `account/rateLimits/read` |
| Gemini | Antigravity CLI `agy usage --json` (1.5.22+), which takes no prompt |
| OpenCode Go | `opencode api --standalone experimental.usage.limits` |
| Venice | No CLI: one `GET` for the balance, key from Keychain |

Venice is the only network request WaneBar makes itself. No telemetry, no update checks, and no reading OAuth tokens or credential files.

<details>
<summary>Model-usage guards and fail-closed checks</summary>

- Antigravity is asked through `agy usage --json` (Antigravity CLI 1.5.22 or later), a subcommand that takes no prompt; an older or unreadable `agy --version` means it is not asked at all.
- A post-check still requires zero turns and zero tokens in every answer.
- If the Claude or Antigravity CLI ever reports model usage, WaneBar pauses that provider until you resume it in Settings or with `wane --resume <provider>`.
- Full rules and source formats live in [docs/SPEC.md](docs/SPEC.md).

</details>

## Install

Requires macOS 14 or later and a Swift 6 toolchain (Xcode 16 or its command line tools).

```sh
git clone https://github.com/ndmik-dev/wanebar.git
cd wanebar
Scripts/bundle.sh --install
```

`Scripts/bundle.sh --install` builds `WaneBar.app`, installs it into `/Applications`, and starts it.

WaneBar tracks whichever of `claude`, `codex`, `agy`, and `opencode` are installed and signed in; the rest show "not found". Settings in the popover toggle providers, refresh interval, notification rules, and launch at login.

<details>
<summary>Where WaneBar looks for CLIs</summary>

A GUI app does not inherit your shell `PATH`. WaneBar checks these folders in order:

- `~/.local/bin`
- `/opt/homebrew/bin`
- `/usr/local/bin`
- `~/.opencode/bin`
- `~/.bun/bin`
- `~/.volta/bin`
- `~/.npm-global/bin`
- `~/.nvm/versions/node/*/bin` (newest Node first)

To install the standalone Antigravity CLI:

```sh
curl -fsSL https://antigravity.google/cli/install.sh | bash
```

</details>

<details>
<summary>Venice API key</summary>

Store the key in your macOS Keychain once. You are prompted for it so it never lands in shell history:

```sh
security add-generic-password -s wane -a venice -w
```

</details>

## CLI

Read the same limits without the menu bar app:

```sh
swift run wane                  # one line per window
swift run wane --json           # JSON output
swift run wane --resume gemini  # resume a paused provider
swift run wane --version
```

```text
Claude    5h        77%  resets in 1h 48m
Codex     Week      34%  resets Thu 12:50 pm
OpenCode  Month     89%  resets Jan 4 12:00 am
Venice    USD    $25.00  balance
```

To keep `wane` on your `PATH`, run `swift build -c release` and copy `.build/release/wane` to `~/.local/bin`.

## Development

```sh
swift build
swift test                       # never starts the real CLIs
WANE_SAMPLE=1 swift run WaneApp  # run the app on sample data
```

SwiftPM only, no Xcode project. `WaneCore` holds the model, parsers, process runner, and providers; `WaneApp` is the SwiftUI menu bar app; `wane` is the CLI.

See [PRODUCT.md](PRODUCT.md) for the rationale and [docs/SPEC.md](docs/SPEC.md) for the full specification and hard rules.

## License

[MIT](LICENSE)
