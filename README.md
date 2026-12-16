<p align="center">
  <img src="docs/images/icon.png" width="84" alt="">
</p>

<h1 align="center">WaneBar</h1>

<p align="center">
  AI coding limits and reset times in your Mac’s menu bar.
  <br><br>
  <a href="#install">Build from source</a> · <a href="#codex-accounts">Codex accounts</a> · <a href="https://ndmik.dev/apps/wanebar/">Website</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/images/popover-light.png">
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/popover-dark.png">
    <img src="docs/images/popover-dark.png" width="330" alt="Codex Work has 4% left this week. Personal has 99%.">
  </picture>
</p>

Four bars track Claude Code, Codex, Gemini and OpenCode Go. Click to see when each limit resets.
If the fill stops before the tick, you’ll run out early at this pace.

Get a heads-up at 20% and 5% remaining, then again when a low limit resets.

<details>
<summary>See it in action · 6 seconds</summary>

<p align="center">
  <img src="docs/images/wanebar.gif" width="420" alt="Opening WaneBar from the menu bar to check two Codex accounts and their reset times. Sample data.">
</p>

</details>

## Install

macOS 14+ and Swift 6 (Xcode 16 or newer, or the corresponding command line tools).

```sh
git clone https://github.com/ndmik-dev/wanebar.git
cd wanebar
Scripts/bundle.sh --install
```

The script builds, verifies and opens WaneBar in `/Applications`.
To update, run `git pull --ff-only` and repeat the last command.

On a fresh install, WaneBar enables the CLIs it finds. Sign in through each CLI.
For Gemini, use Antigravity CLI 1.5.22 or later. Open the gear menu → Settings to change providers or alerts.

### Codex accounts

Use one Codex home folder per login. In Settings, choose **Add Codex account…**
and select the other signed-in `CODEX_HOME` folder. Give each account a short label.

Each gets a card. The Codex bar shows whichever account has the least left.

<details>
<summary>Missing a CLI?</summary>

A GUI app does not inherit your shell `PATH`. WaneBar checks these folders in order:

- `~/.local/bin`
- `/opt/homebrew/bin`
- `/usr/local/bin`
- `~/.opencode/bin`
- `~/.bun/bin`
- `~/.volta/bin`
- `~/.npm-global/bin`
- `~/.nvm/versions/node/*/bin` (newest Node first)

After installing a CLI, enable it in Settings and press ⌘R in the popover.

</details>

<details>
<summary>Optional Venice balance</summary>

Save your API key in macOS Keychain, then enable Venice in Settings.

```sh
security add-generic-password -s wane -a venice -w
```

The standalone CLI also checks for a Venice key. Both try the `wane` service first and `agent-sync` second.

</details>

## Privacy

WaneBar asks the official CLIs for limits without sending prompts or reading OAuth tokens.
If Claude or Antigravity reports model usage during a check, WaneBar pauses that provider.
The only direct API request is for the optional Venice balance. No telemetry or update checks.

[How the checks work](docs/SPEC.md#3-sources) · [Report a bug](https://github.com/ndmik-dev/wanebar/issues/new?template=bug.yml)

<details>
<summary>Command line</summary>

```sh
swift run wane
swift run wane --json
swift run wane --resume gemini
```

The CLI checks all configured sources, including those switched off in the app. Provider pauses still apply.
To keep it on your PATH, build with `swift build -c release` and copy `.build/release/wane` to `~/.local/bin`.

</details>

<details>
<summary>Development</summary>

```sh
swift test
WANE_SAMPLE=1 swift run WaneApp
Scripts/package.sh
```

Sample mode uses fictional readings. Press ⌘1–5 to switch scenes.
The packaging script verifies the app and creates a local ad-hoc signed ZIP and checksum.
The archive is specific to the build machine’s architecture and is not notarized.

</details>

[Changelog](CHANGELOG.md) · [Specification](docs/SPEC.md) · [MIT](LICENSE)
