# WaneBar setup

## CLI locations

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

## Standalone CLI

Homebrew installs `wane` for you. From a source checkout, build with `swift build -c release` and copy `.build/release/wane` to `~/.local/bin`.

The app and CLI read the Venice key from the Keychain item with service `wane` and account `venice`. The Krea login is the item with account `krea`; Disconnect in Settings removes it.

Under **Settings → Krea**, choose **Monthly renewal day** if you know when your plan refills. WaneBar saves the day in `krea-renewal.json` and estimates each cycle from midnight UTC. **Not set** clears the day.

## Development

```sh
swift test
WANE_SAMPLE=1 swift run WaneApp
Scripts/package.sh
```

Sample mode uses fictional readings. Press ⌘1–5 to switch scenes.
The packaging script verifies the app and creates a local ad-hoc signed ZIP and checksum.
The archive is specific to the build machine’s architecture and is not notarized.
