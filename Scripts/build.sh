#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
work=$(mktemp -d /private/tmp/dot-build.XXXXXX)
cache="${DC_CACHE:-$work}"
source Scripts/runtime.sh
source Scripts/dot-ui.sh
export GOCACHE="${GOCACHE:-$cache/gocache}" GOPATH="${GOPATH:-$cache/gopath}" GOTOOLCHAIN=local
flags=(-swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "$cache/modules")
# Build a stable snapshot even if a File Provider updates source mtimes.
mkdir "$work/src"
cp -R App Engine WhatsApp Design Storage LICENSE "$work/src/"
cp Engine/AttachmentText.swift Scripts/tunnel.sh Scripts/notices.sh Scripts/freeze.sh Scripts/python-notices.py "$work/src/"
bash Scripts/stage.sh "$work/src/Gateway"
cd "$work/src"
app="$work/Dot Connect.app"
out="$app/Contents"
mkdir -p "$out/MacOS" "$out/Resources" "$out/Helpers"
bash tunnel.sh "$out/Resources/Tunnel" "${DOT_TUNNEL_ZIP:-$work/tunnel-client.zip}"
cp LICENSE "$out/Resources/LICENSE"
bash freeze.sh
cp -R dist/DotMCP "$out/Resources/"
"$DOT_TEST_PYTHON" -IB python-notices.py > "$out/Resources/PythonNotices.txt"
swiftc "${flags[@]}" -O AttachmentText.swift -o "$out/Helpers/AttachmentText"
codesign --force --timestamp=none --sign - --options runtime "$out/Helpers/AttachmentText"
(cd WhatsApp && go build -trimpath -buildvcs=false -ldflags="-s -w" -o "$out/Helpers/DotWhatsApp" . && bash ../notices.sh > "$out/Resources/ThirdParty.txt")
codesign --force --timestamp=none --sign - --options runtime "$out/Helpers/DotWhatsApp"
cp App/Info.plist "$out/"
plutil -lint "$out/Info.plist"
swiftc "${flags[@]}" Design/Icon.swift -o "$work/icon"
"$work/icon" "$work/assets"
iconutil -c icns "$work/assets/DotConnect.iconset" -o "$out/Resources/DotConnect.icns"
cp "$work/assets/Menu.png" "$out/Resources/"
(cd Engine && go build -trimpath -buildvcs=false -ldflags="-s -w" -o "$out/Helpers/DotMail" .)
codesign --force --timestamp=none --sign - --options runtime "$out/Helpers/DotMail"
digest=$(shasum -a 256 "$out/Helpers/DotMail" | awk '{print $1}')
printf 'let engineFingerprint="%s"\n' "$digest" > "$work/Build.swift"
wa=$(shasum -a 256 "$out/Helpers/DotWhatsApp" | awk '{print $1}')
printf 'let whatsappFingerprint="%s"\n' "$wa" >> "$work/Build.swift"
swiftc "${flags[@]}" -O -whole-module-optimization "${ui_flags[@]}" App/*.swift Storage/*.swift "$work/Build.swift" -o "$out/MacOS/DotConnect"
codesign --force --sign - --timestamp=none --options runtime "$app"
codesign --verify --deep --strict --verbose=2 "$app"
"$out/MacOS/DotConnect" --check-local-mcp
echo "$app"
