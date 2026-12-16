#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir "$root/bin" "$root/Applications"
export PATH="$root/bin:$PATH"
printf '#!/bin/sh\nexit "${OPEN_EXIT:-0}"\n' > "$root/bin/open"
chmod +x "$root/bin/open"
app="$root/Applications/WaneBar.app"
install_app() { Scripts/install.sh build/WaneBar.app "$root/Applications"; }
install_app
touch "$app/previous"
export OPEN_EXIT=1
if install_app; then exit 1; fi
test -f "$app/previous"
export OPEN_EXIT=0
ditto build/WaneBar.app "$root/bad.app"
printf 'invalid' > "$root/bad.app/Contents/MacOS/WaneBar"
if Scripts/install.sh "$root/bad.app" "$root/Applications"; then exit 1; fi
test -f "$app/previous"
install_app
test ! -f "$app/previous"
codesign --verify --strict "$app"
echo "Install, rollback and replacement passed"
