<p align="center"><img src="docs/images/icon.png" width="72" alt=""></p>

<h1 align="center">WaneBar</h1>

<p align="center">
  AI coding limits and reset times in your Mac’s menu bar.<br>
  Claude Code · Codex · Gemini · OpenCode Go
</p>

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/popover-dark.png">
    <img src="docs/images/wanebar.gif" width="360" alt="WaneBar opens to show two Codex accounts. Work has 4% left this week and Personal has 99%. Sample data.">
  </picture>
</p>

<p align="center">
  <a href="#install">Install</a> · <a href="#codex-accounts">Codex accounts</a> · <a href="#cli">CLI</a> · <a href="https://ndmik.dev/apps/wanebar/">Website</a>
</p>

**Will it last until reset?** Each bar shows the tightest limit for one provider.
The tick marks an even pace. If the fill falls short of it, you’re on track to run out early.

Click for exact reset times. WaneBar alerts you at **20%** and **5%** left, then again when a low limit resets.

## Install

Build from source on **macOS 14+** with Swift 6 (Xcode 16+ or matching command line tools).

```sh
git clone https://github.com/ndmik-dev/wanebar.git
cd wanebar
Scripts/bundle.sh --install
```

The script builds, verifies and opens WaneBar in `/Applications`. To update, run `git pull --ff-only` and repeat the last command.

Sign in through your CLIs. WaneBar enables the ones it finds on first launch.
Gemini needs Antigravity CLI (`agy`) 1.5.22+.

**Missing a provider?** Open Settings (⌘,) and turn it on. Press ⌘R in the popover to refresh. [Check CLI locations](docs/setup.md#cli-locations)

### Codex accounts

Already use two logins? Choose **Settings → Add Codex account…** and select the other signed-in `CODEX_HOME` folder. Click the pencil to name each account.

Each login gets its own card. The menu bar shows the one with the least left.

### Venice balance

Save your API key in Keychain, then turn on Venice in Settings.

```sh
security add-generic-password -s wane -a venice -w
```

## CLI

```sh
swift run wane                  # print current limits
swift run wane --json           # pipe them into a script
swift run wane --resume gemini  # resume a paused provider
```

The CLI checks all configured sources, even those switched off in the app. Paused providers stay paused until you resume them. [Install on your PATH](docs/setup.md#standalone-cli)

## Privacy

WaneBar asks the official CLIs for limits without sending prompts or reading OAuth tokens.
If Claude or Antigravity reports model usage during a check, WaneBar pauses that provider.

Only the optional Venice balance uses a direct API request. No telemetry or update checks.

[How checks work](docs/SPEC.md#3-sources) · [Development](docs/setup.md#development) · [Changelog](CHANGELOG.md) · [Report a bug](https://github.com/ndmik-dev/wanebar/issues/new?template=bug.yml) · [MIT](LICENSE)
