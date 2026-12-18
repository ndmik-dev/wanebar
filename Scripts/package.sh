#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product wane
Scripts/bundle.sh
app=build/WaneBar.app
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
test "$(.build/release/wane --version)" = "wane $version"
.build/release/wane --help | grep -q -- '--resume'
if .build/release/wane --invalid >/dev/null 2>&1; then exit 1; else test "$?" = 2; fi
Scripts/test-english.sh
Scripts/test-install.sh
mkdir -p dist
archive="WaneBar-$version-$(uname -m)-adhoc.zip"
ditto -c -k --keepParent "$app" "dist/$archive"
verify=$(mktemp -d)
trap 'rm -rf "$verify"' EXIT
ditto -x -k "dist/$archive" "$verify"
codesign --verify --strict "$verify/WaneBar.app"
(cd dist && shasum -a 256 "$archive" > "$archive.sha256" && shasum -a 256 -c "$archive.sha256")
