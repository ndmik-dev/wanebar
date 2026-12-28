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
  <a href="#install">Install</a> · <a href="#accounts">Accounts</a> · <a href="#cli">CLI</a> · <a href="https://ndmik.dev/apps/wanebar/">Website</a>
</p>

**Is anything running low?** The four bars show the tightest limits for Claude Code, Codex, Gemini and OpenCode Go. Open WaneBar to see optional [Anthropic API credit](#anthropic-api-credit), [Krea units](#krea-compute-units) and [Venice balance](#venice-balance).

**Will it last until reset?** Click to see each limit and its reset time when available.
The tick on a bar marks an even pace. If the fill falls short of it, you’re on track to run out early.

Optional alerts tell you when you hit **20%** or **5%** left and when that limit resets.

## Install

Requires **macOS 14+** and Swift 6 (Xcode 16+ or matching command line tools).

### Homebrew

```sh
brew install ndmik-dev/tap/wanebar
wanebar-install
```

The [tap](https://github.com/ndmik-dev/homebrew-tap) builds locally and installs the `wane` CLI.
Run `brew upgrade wanebar` followed by `wanebar-install` to update the app.

### Build from source

```sh
git clone https://github.com/ndmik-dev/wanebar.git
cd wanebar
Scripts/bundle.sh --install
```

The script builds, verifies and opens WaneBar in `/Applications`. To update, run `git pull --ff-only` and repeat the last command.

### First launch

Sign in through your CLIs. On first launch, choose which ones to track and whether to receive alerts.
Gemini needs Antigravity CLI (`agy`) 1.5.22+.

**Missing a provider?** Open Settings (⌘,) and turn it on. Press ⌘R in the popover to refresh. [Check CLI locations](docs/setup.md#cli-locations)

<a id="codex-accounts"></a>

### Accounts

Use **Settings → Add account…** to track a second login. Choose its signed-in folder and give it a short label, like Work or Personal.

| Provider | Folder to choose |
| --- | --- |
| Claude Code | `CLAUDE_CONFIG_DIR` |
| Codex | `CODEX_HOME` |
| OpenCode Go | `XDG_DATA_HOME` containing `opencode/opencode.db` |

Each login gets a card and its own alerts. The menu bar shows the lowest remaining limit per provider. WaneBar leaves your active login alone.

### Anthropic API credit

See what is left of the monthly API credit that comes with your Claude plan. Install the [Anthropic CLI](https://platform.claude.com/docs/en/cli-sdks-libraries/cli/quickstart) (`ant`), then choose **Settings → Anthropic API → Set up…** to enter the credit and its renewal day and copy the sign-in command.

Anthropic reports your API cost, not the balance, so WaneBar shows an estimate and the age of its data, usually up to 4 hours. Cost that the credit doesn’t cover also counts. The sign-in stays separate from Claude Code and needs an organization admin. Individual accounts have no cost reports. Check that the [Console organization](https://platform.claude.com/settings/organization) you sign in to holds the credit.

### Krea compute units

Choose **Settings → Krea → Connect…** and sign in with your browser. WaneBar keeps this login in your Keychain and only reads the balance. Krea doesn’t report when units renew.

Choose **Monthly renewal day** to see an estimated refill date, a pace tick and low alerts if enabled. WaneBar uses the last day of shorter months. Choose **Not set** to track units alone.

### Venice balance

Save your API key in Keychain, then turn on Venice in Settings.

```sh
security add-generic-password -s wane -a venice -w
```

## CLI

```sh
wane                  # print current limits
wane --json           # pipe them into a script
wane --resume gemini  # resume a paused provider
```

Homebrew puts `wane` on your PATH. From a source checkout, use `swift run wane` or [install it yourself](docs/setup.md#standalone-cli).

The CLI checks all configured sources, even those switched off in the app. Paused providers stay paused until you resume them.

## Privacy

WaneBar asks the official CLIs for limits without sending prompts or reading OAuth tokens.
If Claude or Antigravity reports model usage during a check, WaneBar pauses that provider.

Only the optional Krea and Venice balances use direct API requests. No telemetry or update checks.

[How checks work](docs/SPEC.md#3-sources) · [Development](docs/setup.md#development) · [Changelog](CHANGELOG.md) · [Report a bug](https://github.com/ndmik-dev/wanebar/issues/new?template=bug.yml) · [MIT](LICENSE)
