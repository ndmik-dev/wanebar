#!/bin/sh
# Check app-owned text without changing the user's macOS language.
set -eu
cd "$(dirname "$0")/.."
plist=build/WaneBar.app/Contents/Info.plist
test "$(plutil -extract CFBundleDevelopmentRegion raw "$plist")" = en
test "$(plutil -extract CFBundleLocalizations json -o - "$plist")" = '["en"]'
if /usr/bin/grep -nE '\.localized(Description|FailureReason|RecoverySuggestion)' Sources/WaneApp/*.swift; then
    echo "Use an English recovery message instead of rendering a localized system error." >&2
    exit 1
fi
