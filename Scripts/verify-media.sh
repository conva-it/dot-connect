#!/bin/bash
set -euo pipefail
umask 077
dmg="$1"
mode="$2"
hdiutil verify -quiet "$dmg"
mount=$(mktemp -d /private/tmp/dot-inspect.XXXXXX)
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$dmg"
trap 'hdiutil detach -quiet "$mount"' EXIT
test "$(readlink "$mount/Applications")" = /Applications
test -s "$mount/.DS_Store"
app="$mount/Dot Connect.app"
codesign --verify --strict --deep "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = it.convallaria.dotconnect
"$app/Contents/MacOS/DotConnect" --check-local-mcp
"$app/Contents/MacOS/DotConnect" --check-updater
if [[ "$mode" == distribution ]]; then
    for target in "$dmg" "$app"; do
        codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$target"
        xcrun stapler validate "$target"
    done
    spctl --assess --type open --context context:primary-signature "$dmg"
    spctl --assess --type execute "$app"
fi
