#!/bin/bash
# Extract only the required native client and its notices, never the optional proxy.
set -euo pipefail
umask 077
destination="$1"
archive="$2"
name=tunnel-client-v0.0.23-darwin-arm64
url="https://github.com/openai/tunnel-client/releases/download/v0.0.23/$name.zip"
if [[ ! -f "$archive" ]]; then
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --retry 2 --max-time 180 "$url" -o "$archive"
fi
check() {
    if [[ "$(shasum -a 256 "$1" | awk '{print $1}')" != "$2" ]]; then
        echo 'Tunnel client checksum mismatch. Stopping build.' >&2
        exit 1
    fi
}
check "$archive" 945de1baef2786169f61ea487e6ba5d97ceaa675fa4d4be6f96908eba70232e7
mkdir -p "$destination"
unzip -p "$archive" tunnel-client > "$destination/tunnel-client"
check "$destination/tunnel-client" 3f155c955bc34a52bcb4bca567396d82838c69b68ecf6e89c4657008b6900eb7
chmod 755 "$destination/tunnel-client"
for file in LICENSE NOTICE "$name-licenses.txt"; do
    unzip -p "$archive" "$file" > "$destination/$file"
done
