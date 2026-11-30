#!/bin/sh
# Assembles build/Wane.app from the SwiftPM executable; no Xcode project.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product WaneApp

APP="build/Wane.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/WaneApp "$APP/Contents/MacOS/Wane"
cp Bundling/Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature; a real certificate is only needed to hand the app to someone else.
codesign --force --sign - --identifier dev.ndmik.wane "$APP" >/dev/null 2>&1 || echo "warning: ad-hoc signing failed"
echo "built $APP"

# --install replaces the copy in /Applications and restarts it.
if [ "${1:-}" = "--install" ]; then
	pkill -f "Wane.app/Contents/MacOS/Wane" 2>/dev/null || true
	rm -rf /Applications/Wane.app
	cp -R "$APP" /Applications/Wane.app
	open /Applications/Wane.app
	echo "installed /Applications/Wane.app"
fi
