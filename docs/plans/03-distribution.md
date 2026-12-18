# First launch and source distribution

- [x] Package a local Homebrew tap from a tagged source archive. Verify its checksum,
      CLI and app signature. Require an explicit step to replace /Applications/WaneBar.app.
- [x] Keep app-owned UI and errors in English, independent of system locale.
- [x] Offer setup before checks on new installs. Preserve existing preferences.
- [x] Extend account support only where the official CLI can select an isolated
      profile without reading credentials. Keep signed-out and missing profiles distinct.
- [x] Check popover and Settings in light and dark, empty and multi-account states.
- [x] Run regression tests and packaging. Publication and Developer ID are separate.

Local verification: 244 core tests, 2 app tests, release packaging and
installer rollback. Tested the formula against the v0.2.2 release archive
and a local source archive. UI renders use sample data. Additional CLI
profiles were checked with isolated fixtures, not personal credentials.
