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

codesign --force --sign - --identifier dev.ndmik.wane "$APP"
codesign --verify --strict "$APP"
echo "built $APP"

if [ "${1:-}" = "--install" ]; then
    exec Scripts/install.sh "$APP" /Applications
fi
