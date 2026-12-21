# Sourced only for distribution builds. Extract into a fresh, private build directory.
sparkle="$work/sparkle"
archive="$cache/Sparkle-2.11.0.tar.xz"
mkdir -p "$sparkle" "$cache"
if [[ ! -f "$archive" ]]; then
    curl -fsSL --proto '=https' --proto-redir '=https' --max-time 180 --retry 2 \
        https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-2.11.0.tar.xz \
        -o "$work/sparkle-download"
    mv "$work/sparkle-download" "$archive"
fi
echo "34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e  $archive" | shasum -a 256 -c -
tar xf "$archive" -C "$sparkle"
codesign --verify --deep --strict "$sparkle/Sparkle.framework"
for tool in generate_keys sign_update generate_appcast; do
    codesign --verify --strict "$sparkle/bin/$tool"
done
