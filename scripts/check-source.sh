#!/usr/bin/env bash
# Strict static compile and negative authentication-constructor boundary probe.
set -euo pipefail
cd "$(dirname "$0")/.."
T=/tmp/mt-toolchain
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
GHC="$T/usr/lib/ghc/bin/ghc"
args=(-B"$T/usr/lib/ghc/lib" -isrc -fno-code -fforce-recomp -Wall -Werror -package aeson -package crypton -package memory -package uuid -package postgresql-simple -package hspec -package async -package QuickCheck)
"$GHC" "${args[@]}" test/Main.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package process test/IdentityHttpLab.hs
probe=$(mktemp -d /tmp/mt-identity-probe.XXXXXX)
trap 'rm -rf "$probe"' EXIT
cat > "$probe/Forge.hs" <<'HS'
module Forge where
import Core.Types
import Modules.Identity.Context
forge :: AccountId -> AccountContext
forge = verifiedAccount
HS
if "$GHC" "${args[@]}" "$probe/Forge.hs" > "$probe/forge.log" 2>&1; then
  echo 'FAIL: unsafe AccountId conversion compiled' >&2; exit 1
fi
grep -q 'verifiedAccount' "$probe/forge.log"
grep -qi 'not in scope' "$probe/forge.log"
echo 'PASS: cannot construct verified AccountContext from arbitrary AccountId'
