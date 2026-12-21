#!/bin/bash
# Produce local test media from a verified build. No credentials or user data.
set -euo pipefail
umask 077
app="${1:?Expected Dot Connect.app}"
destination="${2:?Expected output directory}"
test "$(basename "$app")" = 'Dot Connect.app'
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" = it.convallaria.dotconnect
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
codesign --verify --deep --strict "$app"
prefix="Dot-Connect-$version-arm64"
stage=$(mktemp -d /private/tmp/dot-media.XXXXXX)
mkdir -p "$destination" "$stage/image"
test ! -e "$destination/$prefix.dmg"
test ! -e "$destination/$prefix.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$prefix.zip"
ditto -x -k "$stage/$prefix.zip" "$stage/image"
codesign --verify --deep --strict "$stage/image/Dot Connect.app"
"$stage/image/Dot Connect.app/Contents/MacOS/DotConnect" --check-local-mcp
ln -s /Applications "$stage/image/Applications"
hdiutil create -quiet -volname "Dot Connect" -fs HFS+ -srcfolder "$stage/image" -format UDZO "$stage/$prefix.dmg"
hdiutil verify -quiet "$stage/$prefix.dmg"
mv "$stage/$prefix.zip" "$stage/$prefix.dmg" "$destination/"
cd "$destination"
shasum -a 256 "$prefix.dmg" "$prefix.zip" > SHA256.txt
echo "Verified · $prefix"
