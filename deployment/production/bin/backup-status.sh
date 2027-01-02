#!/bin/bash
# Read-only operator status; no data deletion or automatic offsite transfer.
set -euo pipefail
source "$(dirname "$0")/database-profile.sh"
[[ $# == 1 && -d $1 && $(stat -c %a "$1") == 700 ]] || exit 1
latest=$(find "$1" -mindepth 1 -maxdepth 1 -type d -name "$runtime_profile-*" -printf '%T@ %p\n' | sort -nr | sed -n 1p | cut -d' ' -f2-)
[[ -n $latest ]] || { echo 'No complete backup.' >&2; exit 1; }
(cd "$latest" && sha256sum -c SHA256SUMS >/dev/null)
age=$(( $(date +%s) - $(stat -c %Y "$latest") ))
free_kib=$(df --output=avail "$1" | tail -n1 | tr -d ' ')
printf 'Latest complete backup age: %s seconds; available disk: %s KiB\n' "$age" "$free_kib"
(( age <= 93600 && free_kib >= 1048576 )) || { echo 'Review backup age or remaining disk space.' >&2; exit 1; }
