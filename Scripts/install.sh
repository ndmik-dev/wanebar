#!/bin/sh
# Stage on the destination volume so both replacement and rollback are renames.
set -eu
source_app=$1
dest=$2
app="$dest/WaneBar.app"
stage=$(mktemp -d "$dest/.wanebar.XXXXXX")
cleanup() {
    if [ -e "$stage/previous.app" ]; then
        if [ -e "$app" ] || ! mv "$stage/previous.app" "$app"; then
            echo "Previous copy kept at $stage/previous.app" >&2
            return
        fi
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

ditto "$source_app" "$stage/WaneBar.app"
codesign --verify --strict "$stage/WaneBar.app"
for bundle in "$stage/WaneBar.app" "$app"; do
    [ ! -L "$bundle" ] || exit 1
    [ -e "$bundle" ] || continue
    [ "$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")" = dev.ndmik.wane ] || exit 1
done
if [ "$dest" = /Applications ]; then
    # Only stop the installed copy, never sample builds or an unrelated Wane.app.
    pattern='^/Applications/WaneBar[.]app/Contents/MacOS/WaneBar([[:space:]]|$)'
    pkill -f "$pattern" || true
    i=0
    while pgrep -f "$pattern" >/dev/null; do
        if [ "$i" -ge 50 ]; then echo "Quit WaneBar before updating." >&2; exit 1; fi
        sleep 0.1
        i=$((i + 1))
    done
fi
if [ -e "$app" ]; then mv "$app" "$stage/previous.app"; fi
mv "$stage/WaneBar.app" "$app"
if ! open "$app"; then
    mv "$app" "$stage/failed.app"
    echo "Launch failed. Restoring the previous installation." >&2
    exit 1
fi
trap - EXIT
rm -rf "$stage"
echo "Installed $app"
