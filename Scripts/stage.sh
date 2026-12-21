#!/bin/bash
# Keep tests, local environments and Python caches out of the frozen application.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$1"
mkdir -p "$dest"/{mailcore,reader}
cp Gateway/{catalog,local,mail_adapter,remote,settings,transport,tunnel,whatsapp_reader}.py "$dest/"
cp Gateway/mailcore/*.py "$dest/mailcore/"
cp Gateway/reader/*.py "$dest/reader/"
