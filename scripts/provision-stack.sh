#!/usr/bin/env bash
# Official pinned Stack binary, isolated local tools only.
set -euo pipefail
[[ $(uname -m) == x86_64 ]] || { echo 'Target lab requires x86_64.' >&2; exit 1; }
destination=/tmp/mt-stack-bin
mkdir -p "$destination"
archive="$destination/stack"
checksum=67c66e918801c41ae4d286b1c91f9124f691c1c7d56071b53889cf4a5c667550
if [[ ! -f $archive ]]; then
  curl -fL --connect-timeout 15 --max-time 180 \
    https://github.com/commercialhaskell/stack/releases/download/v3.11.1/stack-3.11.1-linux-x86_64-bin \
    -o "$archive"
fi
printf '%s  %s\n' "$checksum" "$archive" | sha256sum -c
chmod +x "$archive"
"$archive" --version
