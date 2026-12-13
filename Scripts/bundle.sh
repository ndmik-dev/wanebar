#!/bin/sh
# Assembles build/WaneBar.app from the SwiftPM executable; no Xcode project.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product WaneApp

APP="build/WaneBar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/WaneApp "$APP/Contents/MacOS/WaneBar"
cp Bundling/Info.plist "$APP/Contents/Info.plist"
cp Bundling/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature; a real certificate is only needed to hand the app to someone else.
codesign --force --sign - --identifier dev.ndmik.wane "$APP" >/dev/null 2>&1 || echo "warning: ad-hoc signing failed"
echo "built $APP"

# --install replaces the copy in /Applications and restarts it; the old Wane.app goes too.
if [ "${1:-}" = "--install" ]; then
	pkill -f "WaneBar.app/Contents/MacOS/WaneBar" 2>/dev/null || true
	pkill -f "/Applications/Wane.app/Contents/MacOS/Wane" 2>/dev/null || true
	# The app stops its running CLIs before it exits (up to a few seconds); `open` would reuse it.
	i=0
	while pgrep -f "WaneBar.app/Contents/MacOS/WaneBar" >/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
	if pgrep -f "WaneBar.app/Contents/MacOS/WaneBar" >/dev/null; then
		echo "error: the running WaneBar did not quit; quit it and run this again" >&2
		exit 1
	fi
	rm -rf /Applications/WaneBar.app /Applications/Wane.app
	cp -R "$APP" /Applications/WaneBar.app
	open /Applications/WaneBar.app
	echo "installed /Applications/WaneBar.app"
fi
