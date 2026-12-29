#!/usr/bin/env bash
set -euo pipefail
front="$(realpath "${1:?pass exact local frontend checkout folder}")"
root="$(cd "$(dirname "$0")/.." && pwd)"
esbuild=$(find "$front/node_modules/.pnpm" -path '*/esbuild/bin/esbuild' | head -1)
[ -n "$esbuild" ]
out="$(mktemp --suffix=.cjs)"; trap 'rm -f "$out"' EXIT
"$esbuild" "$root/contract-tests/frontend-probe.ts" --bundle --platform=node --target=node22 --tsconfig="$front/tsconfig.json" "--alias:@minimaltype-front=$front" "--alias:@=$front" --outfile="$out"
node "$out"
