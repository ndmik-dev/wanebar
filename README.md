<h1 align="center">WaneBar</h1>

<p align="center">
  How much of your AI coding subscriptions is left, one glance from the menu bar.
</p>

<p align="center">
  <img src="docs/images/popover-dark.png" width="330" alt="WaneBar popover: Claude, Codex, Gemini, OpenCode limits and a Venice balance">
</p>

<p align="center">
  Claude Code · Codex · Gemini (Antigravity) · OpenCode Go · Venice
</p>

---

**In the menu bar**, four slim bars, one per subscription, each as full as its
tightest window. No colour, no numbers: just whether something is running low.

**On click**, every window on one line: what's left, when it resets
(`in 1h 48m`, `Tomorrow 2:00 am`, `Wed 2:45 am`), and a tick where even
spending would put you now. Fill left of the tick: you're spending faster.

**Unprompted**, a notification when a window drops to 20% and 5%, and when it
comes back after a reset.

## Nothing borrowed

WaneBar asks the official CLIs, the same way their own `/usage` screens do. It
spends no tokens, reads no OAuth tokens and calls no private endpoints.

| | Source |
|---|---|
| Claude | `claude` control request `get_usage` |
| Codex | `codex app-server` `account/rateLimits/read` |
| Gemini | Antigravity CLI `agy -p /usage`, guarded against ever reaching the model |
| OpenCode | `opencode api --standalone experimental.usage.limits` |
| Venice | no CLI: one `GET` for the balance, key from your Keychain |

The Venice balance is the only request WaneBar makes itself. No telemetry, no
update checks. Details and hard rules: [docs/SPEC.md](docs/SPEC.md).

## Install

```sh
Scripts/bundle.sh --install   # builds WaneBar.app into /Applications
```

WaneBar tracks whichever of `claude`, `codex`, `agy` and `opencode` are
installed and signed in; the rest show "not found". Antigravity's CLI:
`curl -fsSL https://antigravity.google/cli/install.sh | bash`.

For Venice, put the API key in the Keychain once (you're prompted for it, so
it never lands in shell history):

```sh
security add-generic-password -s wane -a venice -w
```

## CLI

```sh
swift run wane          # one line per window
swift run wane --json
swift run wane --resume gemini   # after a guard pause
```

```
Claude    5h        77%  resets in 1h 48m
Codex     Week      34%  resets Thu 12:50 pm
OpenCode  Month     89%  resets Jan 4 12:00 am
Venice    USD    $25.00  balance
```

macOS 14+ · Swift 6 · SwiftPM, no Xcode project · [MIT](LICENSE)
