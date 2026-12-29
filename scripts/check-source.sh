#!/usr/bin/env bash
# Strict static compile and negative authentication-constructor boundary probe.
set -euo pipefail
cd "$(dirname "$0")/.."
T=/tmp/mt-toolchain
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
GHC="$T/usr/lib/ghc/bin/ghc"
args=(-B"$T/usr/lib/ghc/lib" -isrc -itest -fno-code -fforce-recomp -Wall -Wcompat -Wincomplete-patterns -Werror -package aeson -package crypton -package memory -package uuid -package postgresql-simple -package hspec -package async -package QuickCheck)
"$GHC" "${args[@]}" test/Main.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package process -package servant-server -package tagged test/IdentityHttpLab.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package unix -package servant-server -package tagged dev/MvpMain.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package unix -package servant-server -package tagged app/AlphaMain.hs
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
cat > "$probe/ForgeTransaction.hs" <<'HS'
module ForgeTransaction where
import Infrastructure.DB.Transaction
unsafeOwner = ownerContext
unsafeAuthorization = assertAccount
HS
if "$GHC" "${args[@]}" "$probe/ForgeTransaction.hs" > "$probe/transaction.log" 2>&1; then
  echo 'FAIL: low-level authorization helpers are exported' >&2; exit 1
fi
grep -q 'ownerContext' "$probe/transaction.log"
grep -q 'assertAccount' "$probe/transaction.log"
grep -qi 'not in scope' "$probe/transaction.log"
echo 'PASS: low-level owner and authorization helpers are not exported'

