#!/usr/bin/env bash
# One pinned formatter for all application, library, and test Haskell files.
set -euo pipefail
cd "$(dirname "$0")/.."
T=/tmp/mt-toolchain
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
formatter="$T/usr/bin/ormolu"
version=$("$formatter" --version)
printf '%s\n' "$version"
[[ $version == ormolu\ 0.7.2.0$'\n'* ]] || { echo 'Unexpected Ormolu version.' >&2; exit 1; }
mode=${1:-check}
case "$mode" in
  check|inplace) ;;
  *) echo 'Usage: check-haskell-format.sh [check|inplace]' >&2; exit 2 ;;
esac
find src app test dev -type f -name '*.hs' -print0 | sort -z | xargs -0 "$formatter" --mode "$mode"
