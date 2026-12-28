#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
mode="${1:-local}"
identity=-
stamp=--timestamp=none
case "$mode" in
    local|preview|ci) ;;
    distribution)
        identity="${DOT_SIGN_HASH:?Select a Developer ID Application certificate}"
        [[ "$identity" =~ ^[0-9A-F]{40}$ ]]
        security find-identity -v -p codesigning | grep -E " $identity \"Developer ID Application: " >/dev/null
        stamp=--timestamp
        ;;
    *) exit 2 ;;
esac
sign() {
    # Library validation requires a real signing team for a dynamic framework.
    if [[ "$mode" == preview || "$mode" == ci ]]; then
        codesign --force --timestamp=none --sign - "$1" 2>"$work/codesign.err"
        codesign --verify --strict "$1"
        return
    fi
    codesign --force "$stamp" --sign "$identity" --options runtime "$1" 2>"$work/codesign.err" ||
        { echo "Signing failed for $(basename "$1")" >&2; exit 1; }
    codesign --verify --strict "$1"
}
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
if [[ "$mode" != local ]]; then
    source Scripts/sparkle.sh
    cp Scripts/{Updates.plist,sign-runtime.py} "$work/src/"
fi
cd "$work/src"
app="$work/Dot Connect.app"
out="$app/Contents"
mkdir -p "$out/MacOS" "$out/Resources" "$out/Helpers"
bash tunnel.sh "$out/Resources/Tunnel" "${DOT_TUNNEL_ZIP:-$work/tunnel-client.zip}"
cp LICENSE "$out/Resources/LICENSE"
if [[ "$mode" != local ]]; then
    client="$out/Resources/Tunnel/tunnel-client"
    original=$(shasum -a 256 "$client" | cut -d' ' -f1)
    sign "$client"
    # tunnel.sh authenticated the original. Pin its signed copy in this snapshot only.
    "$DOT_TEST_PYTHON" -IB - "$client" "$original" <<'PYTHON'
import hashlib, pathlib, sys
source = pathlib.Path("Gateway/tunnel.py")
data = source.read_text()
if data.count(sys.argv[2]) != 1:
    raise SystemExit("Unexpected tunnel pin")
source.write_text(data.replace(sys.argv[2], hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest()))
PYTHON
fi
bash freeze.sh
cp -R dist/DotMCP "$out/Resources/"
"$DOT_TEST_PYTHON" -IB python-notices.py > "$out/Resources/PythonNotices.txt"
swiftc "${flags[@]}" -O AttachmentText.swift -o "$out/Helpers/AttachmentText"
sign "$out/Helpers/AttachmentText"
(cd WhatsApp && go build -trimpath -buildvcs=false -ldflags="-s -w" -o "$out/Helpers/DotWhatsApp" . && bash ../notices.sh > "$out/Resources/ThirdParty.txt")
sign "$out/Helpers/DotWhatsApp"
cp App/Info.plist "$out/"
if [[ "$mode" != local ]]; then
    "$DOT_TEST_PYTHON" -IB sign-runtime.py "$out/Resources/DotMCP" "$identity"
    mkdir -p "$out/Frameworks"
    framework="$out/Frameworks/Sparkle.framework"
    ditto "$sparkle/Sparkle.framework" "$framework"
    cp "$sparkle/LICENSE" "$out/Resources/SparkleLicense.txt"
    nested="$framework/Versions/B"
    for component in Autoupdate Updater.app XPCServices/{Downloader,Installer}.xpc; do
        sign "$nested/$component"
    done
    sign "$framework"
    ui_flags+=(-D PUBLIC_UPDATES -F "$out/Frameworks" -framework Sparkle
            -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
    /usr/libexec/PlistBuddy -c 'Merge Updates.plist' "$out/Info.plist"
    if [[ "$mode" != distribution ]]; then
        plutil -replace SUEnableAutomaticChecks -bool false "$out/Info.plist"
        plutil -replace SUAutomaticallyUpdate -bool false "$out/Info.plist"
        plutil -replace SUFeedURL -string https://example.invalid/appcast.xml "$out/Info.plist"
        if [[ "$mode" == preview ]]; then
            key=$("$sparkle/bin/generate_keys" --account it.convallaria.dotconnect.preview -p)
            [[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]]
            plutil -replace SUPublicEDKey -string "$key" "$out/Info.plist"
        fi
    fi
fi
plutil -lint "$out/Info.plist"
swiftc "${flags[@]}" -O Design/Icon.swift -o "$work/icon"
"$work/icon" "$work/assets"
iconutil -c icns "$work/assets/DotConnect.iconset" -o "$out/Resources/DotConnect.icns"
cp "$work/assets"/Menu*.png Design/Convallaria.svg "$out/Resources/"
test "$(find "$out/Resources" -maxdepth 1 -name 'Menu*.png' | wc -l)" -eq 24
(cd Engine && go build -trimpath -buildvcs=false -ldflags="-s -w" -o "$out/Helpers/DotMail" .)
sign "$out/Helpers/DotMail"
digest=$(shasum -a 256 "$out/Helpers/DotMail" | awk '{print $1}')
printf 'let engineFingerprint="%s"\n' "$digest" > "$work/Build.swift"
wa=$(shasum -a 256 "$out/Helpers/DotWhatsApp" | awk '{print $1}')
printf 'let whatsappFingerprint="%s"\n' "$wa" >> "$work/Build.swift"
swiftc "${flags[@]}" -O -whole-module-optimization "${ui_flags[@]}" App/*.swift Storage/*.swift "$work/Build.swift" -o "$out/MacOS/DotConnect"
# Fail before notarization if any bundled binary contains a path from the
# builder's home directory. Never print the path or its surrounding bytes.
python3 -IB - "$app" "$mode" <<'PYTHON'
import os
from pathlib import Path
import sys

app = Path(sys.argv[1])
home = Path.home()
workspace = os.environ.get("GITHUB_WORKSPACE")
hosted_check = sys.argv[2] in ("ci", "local") and os.environ.get("GITHUB_ACTIONS") == "true"
for item in app.rglob("*"):
    if item.is_symlink() or not item.is_file():
        continue
    root = home
    # Some pinned Python wheels are themselves built on GitHub runners.
    # Their upstream source paths share the runner home, but not our checkout.
    # Distribution builds always scan the entire home prefix in every file.
    if hosted_check and workspace and item.is_relative_to(app / "Contents/Resources/DotMCP"):
        root = Path(workspace)
    prefix = str(root) + "/"
    markers = (os.fsencode(prefix), prefix.encode("utf-16le"), prefix.encode("utf-16be"))
    data = item.read_bytes()
    if any(marker in data for marker in markers):
        sys.exit("Local build path found in app bundle")
print("Bundle path check passed")
PYTHON
sign "$app"
# Signing creates new CodeResources files. Make the whole bundle readable by other Mac users.
chmod -R a+rX,go-w "$app"
if [[ "$mode" != local ]]; then
    "$out/MacOS/DotConnect" --check-updater
fi
codesign --verify --deep --strict --verbose=2 "$app"
"$out/MacOS/DotConnect" --check-local-mcp
echo "$app"
