#!/bin/bash
# Called by release.sh after checking the build, before signing the disk image.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
app="$1"
dmg="$2"
test ! -e "$dmg"
test "$(basename "$app")" = 'Dot Connect.app'
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = it.convallaria.dotconnect
codesign --verify --deep --strict "$app"
stage=$(mktemp -d /private/tmp/dot-layout.XXXXXX)
export UV_CACHE_DIR="${DC_CACHE:-$stage}/uv-cache"
uv venv --quiet --python 3.12 "$stage/tools"
uv pip install --quiet --only-binary=:all: --require-hashes \
    --python "$stage/tools/bin/python" -r Scripts/requirements-media.txt
swiftc -module-cache-path "${DC_CACHE:-$stage}/modules" Design/Installer.swift -o "$stage/render"
"$stage/render" "$stage" Design/Convallaria.svg
"$stage/tools/bin/dmgbuild" -s Scripts/installer.py -D "app=$app" \
    -D "background=$stage/Install.png" "Dot Connect" "$dmg"
hdiutil verify -quiet "$dmg"
