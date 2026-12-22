#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
work=$(mktemp -d /private/tmp/dot-check.XXXXXX)
cache="${DC_CACHE:-$work}"
source Scripts/runtime.sh
export GOCACHE="${GOCACHE:-$cache/gocache}" GOPATH="${GOPATH:-$cache/gopath}" GOTOOLCHAIN=local
flags=(-swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "$cache/modules" -whole-module-optimization)
source Scripts/dot-ui.sh
swift test "${ui_args[@]}"
cp -R App Engine Tests Storage Design WhatsApp "$work/"
bash Scripts/stage.sh "$work/Gateway"
cp Gateway/test*.py "$work/Gateway/"
cd "$work"
(cd Engine && go vet ./... && go test -count=1 -race ./...)
(cd WhatsApp && go mod verify && go vet ./... && go test -count=1 -race ./...)
(cd Gateway && "$DOT_TEST_PYTHON" -B -m unittest discover)
swiftc "${flags[@]}" Storage/*.swift Tests/StorageTests.swift -o StorageRunner
./StorageRunner
# Use a dedicated test bundle, separate from the installed application.
bundle="$work/Check.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Helpers"
cp App/Info.plist "$bundle/"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier it.convallaria.dotconnect.integration' "$bundle/Info.plist"
(cd Engine && go build -trimpath -buildvcs=false -o "$bundle/Helpers/DotMail" .)
codesign --force --sign - --timestamp=none "$bundle/Helpers/DotMail"
digest=$(shasum -a 256 "$bundle/Helpers/DotMail" | awk '{print $1}')
printf 'let engineFingerprint="%s"\n' "$digest" > Build.swift
echo 'let whatsappFingerprint=""' >> Build.swift
swiftc "${flags[@]}" -D WHATSAPP_TESTS App/WhatsApp*.swift Tests/WhatsAppTests.swift Build.swift -o WhatsAppRunner
./WhatsAppRunner
swiftc "${flags[@]}" App/Brand.swift Tests/BrandTests.swift -o BrandRunner
./BrandRunner
swiftc "${flags[@]}" App/CredentialsVault.swift Tests/CredentialsTests.swift -o CredentialsRunner
./CredentialsRunner
swiftc "${flags[@]}" App/{Models,State,Worker}.swift Storage/*.swift Tests/AccountFlow.swift Build.swift -o flow
./flow
if [[ " $* " == *" --keychain "* ]]; then
    swiftc "${flags[@]}" App/{Models,Worker}.swift Storage/*.swift Tests/Integration.swift Build.swift -o "$bundle/MacOS/DotConnect"
    codesign -f -s - --timestamp=none "$work/Check.app"
    "$bundle/MacOS/DotConnect"
fi
if [[ " $* " == *" --screens "* ]]; then
    swiftc "${flags[@]}" -O Design/Icon.swift -o draw
    ./draw "$work/assets"
    swiftc "${flags[@]}" "${ui_flags[@]}" -D SCREENSHOTS App/*.swift Storage/*.swift Tests/Preview.swift Build.swift -o preview
    ./preview "$work"
fi
echo "Test output in $work"
