#!/bin/bash
# Keep all credentials on the maintainer's Mac. Default to an offline, ad hoc build.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
mode="${1:-ci}"
publish=false
case "$mode" in
    ci|preview|distribution) ;;
    publish) mode=distribution; publish=true ;;
    *) echo 'Usage: bash Scripts/release.sh [ci|preview|distribution|publish]' >&2; exit 2 ;;
esac
repo=conva-it/dot-connect
version=$(plutil -extract CFBundleShortVersionString raw App/Info.plist)
build=$(plutil -extract CFBundleVersion raw App/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]]
tag="v$version"
profile=dot-connect-public
account=it.convallaria.dotconnect.preview
prefix=https://example.invalid/
work=$(mktemp -d /private/tmp/dot-release.XXXXXX)
cache="${DC_CACHE:-$work/cache}"
export DC_CACHE="$cache"
mkdir -p "$cache"
assets="$work/assets"
mkdir "$assets"
dmg="$assets/Dot-Connect-$version-arm64.dmg"
fail() { echo "$1" >&2; exit 1; }

if [[ "$mode" == distribution ]]; then
    account=it.convallaria.dotconnect.updates
    prefix="https://github.com/$repo/releases/download/$tag/"
    ids=$(security find-identity -v -p codesigning | awk '/"Developer ID Application: / {print $2}')
    export DOT_SIGN_HASH="${DOT_SIGN_HASH:-$ids}"
    [[ "$DOT_SIGN_HASH" =~ ^[0-9A-F]{40}$ ]] && grep -Fxq "$DOT_SIGN_HASH" <<< "$ids" ||
        fail 'Select exactly one valid Developer ID Application certificate.'
    xcrun notarytool history --keychain-profile "$profile" --output-format json >/dev/null 2>&1 ||
        fail 'Configure the dot-connect-public notarytool profile in Keychain.'
    [[ -z "$(git status --porcelain --ignored)" ]] || fail 'Use a clean checkout.'
    unset DOT_TEST_PYTHON DOT_TUNNEL_ZIP
    commit=$(git rev-parse HEAD)
    python3 Scripts/check-source.py
    if "$publish"; then
        [[ "$(gh api "repos/$repo/commits/main" --jq .sha)" == "$commit" ]] || fail 'Push reviewed source first.'
        latest=$(gh api --paginate "repos/$repo/releases" --jq '.[] | select(.draft == false) | .tag_name' |
            grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)
        [[ "$(printf '%s\n' "$latest" "$tag" | sort -V | tail -1)" == "$tag" && "$latest" != "$tag" ]] ||
            fail 'Release version must increase.'
        old=$(gh api -H 'Accept: application/vnd.github.raw+json' "repos/$repo/contents/App/Info.plist?ref=$latest" |
            plutil -extract CFBundleVersion raw -)
        [[ "$old" =~ ^[1-9][0-9]*$ && "$build" -gt "$old" ]] || fail 'Increase CFBundleVersion.'
        [[ "$(gh api "repos/$repo/git/matching-refs/tags/$tag" --jq 'length')" == 0 ]] || fail 'Tag already exists.'
    fi
fi

if [[ "$mode" != ci ]]; then
    source Scripts/sparkle.sh
    if [[ "$mode" == preview ]]; then
        "$sparkle/bin/generate_keys" --account "$account" >/dev/null
    else
        public=$("$sparkle/bin/generate_keys" --account "$account" -p)
        [[ "$public" == "$(plutil -extract SUPublicEDKey raw Scripts/Updates.plist)" ]] ||
            fail 'Incorrect release key. Restore the original Sparkle signing key.'
        bash Scripts/check.sh
    fi
fi

notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --output-format json |
        python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)["status"]=="Accepted" else 1)' ||
        fail 'Notarization failed. Inspect notarytool history and log locally.'
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}

bash Scripts/build.sh "$mode" | tee "$work/output"
app=$(tail -1 "$work/output")
[[ -d "$app" && "$(basename "$app")" == 'Dot Connect.app' ]]
if [[ "$mode" == distribution ]]; then
    ditto -c -k --keepParent "$app" "$work/application.zip"
    notarize "$work/application.zip" "$app"
fi
bash Scripts/media.sh "$app" "$dmg"
if [[ "$mode" == distribution ]]; then
    codesign --sign "$DOT_SIGN_HASH" --timestamp --identifier it.convallaria.dotconnect.dmg "$dmg"
    notarize "$dmg" "$dmg"
fi
bash Scripts/verify-media.sh "$dmg" "$mode"
if [[ "$mode" != ci ]]; then
    "$sparkle/bin/generate_appcast" --account "$account" --maximum-deltas 0 \
        --download-url-prefix "$prefix" "$assets"
    python3 -IB Scripts/verify-feed.py "$sparkle" "$mode" "$assets" App/Info.plist
    (cd "$assets" && shasum -a 256 "$(basename "$dmg")" appcast.xml > SHA256.txt)
fi
if "$publish"; then
    [[ -z "$(git status --porcelain --ignored)" && "$(git rev-parse HEAD)" == "$commit" ]]
    [[ "$(gh api "repos/$repo/commits/main" --jq .sha)" == "$commit" ]]
    (cd "$assets" && shasum -a 256 -c SHA256.txt)
    gh release create "$tag" --repo "$repo" --target "$commit" --draft \
        --title "Dot Connect $version" --notes-file docs/release-notes.md \
        "$dmg" "$assets/appcast.xml" "$assets/SHA256.txt"
    gh release download "$tag" --repo "$repo" --dir "$work/download" --pattern '*'
    (cd "$work/download" && shasum -a 256 -c "$assets/SHA256.txt")
    gh release edit "$tag" --repo "$repo" --draft=false --latest
    curl -fsSL --proto '=https' --proto-redir '=https' --retry 5 --retry-all-errors \
        "https://github.com/$repo/releases/latest/download/appcast.xml" -o "$work/live.xml"
    cmp "$assets/appcast.xml" "$work/live.xml"
fi
echo "Verified $mode artifacts in $assets"
