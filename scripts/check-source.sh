#!/usr/bin/env bash
# Strict static compile and negative authentication-constructor boundary probe.
set -euo pipefail
cd "$(dirname "$0")/.."
T=/tmp/mt-toolchain
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
GHC="$T/usr/lib/ghc/bin/ghc"
args=(-B"$T/usr/lib/ghc/lib" -isrc -itest -fno-code -fforce-recomp -Wall -Wcompat -Wincomplete-patterns -Werror -package aeson -package crypton -package memory -package uuid -package postgresql-simple -package postgresql-libpq -package stm -package hspec -package async -package QuickCheck)
"$GHC" "${args[@]}" test/Main.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package process -package case-insensitive -package unix test/ProductionContextLab.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package process -package case-insensitive -package unix test/EntryVerifierHarness.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package process -package servant-server -package tagged test/IdentityHttpLab.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package unix -package servant-server -package tagged dev/MvpMain.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package unix -package servant-server -package tagged app/AlphaMain.hs
"$GHC" "${args[@]}" -package wai -package warp -package http-types -package network -package unix -package servant-server -package tagged app/ProductionMain.hs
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
cat > "$probe/ForgeNamespace.hs" <<'HS'
module ForgeNamespace where
import Core.Types
import Modules.Identity.Context
import qualified Data.ByteString as B
import Data.Time (UTCTime)
forge :: AccountId -> B.ByteString -> UTCTime -> AccountContext
forge = AccountContext Production
HS
if "$GHC" "${args[@]}" "$probe/ForgeNamespace.hs" > "$probe/namespace.log" 2>&1; then
  echo 'FAIL: production namespace context forged' >&2; exit 1
fi
grep -q 'AccountContext' "$probe/namespace.log"
grep -Eqi 'not in scope|Illegal term-level use' "$probe/namespace.log"
cat > "$probe/ForgeLane.hs" <<'HS'
module ForgeLane where
import Modules.Identity.Context
forgeLane = Production
HS
if "$GHC" "${args[@]}" "$probe/ForgeLane.hs" > "$probe/lane.log" 2>&1; then
  echo 'FAIL: production namespace discriminator exported' >&2; exit 1
fi
grep -q 'Production' "$probe/lane.log"
grep -qi 'not in scope' "$probe/lane.log"
echo 'PASS: cannot forge or relabel production AccountContext namespace'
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

cat > "$probe/ForgeEntry.hs" <<'HS'
module ForgeEntry where
import Modules.Identity.ProductionEntry
forgeAssertion = TrustedAssertion
forgeGrant = ProductionGrant
forgeBinding = BrowserBinding
HS
if "$GHC" "${args[@]}" "$probe/ForgeEntry.hs" > "$probe/entry.log" 2>&1; then
  echo 'FAIL: production entry raw constructors exposed' >&2; exit 1
fi
grep -q 'TrustedAssertion' "$probe/entry.log"
grep -q 'ProductionGrant' "$probe/entry.log"
grep -q 'BrowserBinding' "$probe/entry.log"
grep -Eqi 'not in scope|Illegal term-level use' "$probe/entry.log"
cat > "$probe/ShowEntryGrant.hs" <<'HS'
module ShowEntryGrant where
import Modules.Identity.ProductionEntry
leak :: ProductionGrant -> String
leak = show
HS
if "$GHC" "${args[@]}" "$probe/ShowEntryGrant.hs" > "$probe/show-entry.log" 2>&1; then
  echo 'FAIL: production bearer grant Show instance exposed' >&2; exit 1
fi
grep -qi 'No instance for.*Show' "$probe/show-entry.log"
echo 'PASS: production entry raw constructors and grant Show are unavailable'

cat > "$probe/ForgePool.hs" <<'HS'
module ForgePool where
import Infrastructure.DB.RolePool
import Infrastructure.DB.RoleComposition
forgeCapacity = PoolCapacity
forgeWait = PoolWaitPolicy
forgePool = RolePool
forgeRole = RolePlan
forgeComposition = PoolComposition
forgePolicy = ReadinessPolicy
forgeMonitor = ReadinessMonitor
HS
if "$GHC" "${args[@]}" "$probe/ForgePool.hs" > "$probe/pool.log" 2>&1; then
  echo 'FAIL: role pool/budget/monitor policy constructors exposed' >&2; exit 1
fi
for constructor in PoolCapacity PoolWaitPolicy RolePool RolePlan PoolComposition ReadinessPolicy ReadinessMonitor; do
  grep -q "$constructor" "$probe/pool.log"
done
grep -Eqi 'not in scope|Illegal term-level use' "$probe/pool.log"
echo 'PASS: cannot forge role pool, bounded wait, budget/composition or readiness policy/monitor constructors'

cat > "$probe/ForgeArchive.hs" <<'HS'
module ForgeArchive where
import Infrastructure.DB.ConnectionUse
import Infrastructure.HTTP.ProductionArchiveKey
import Infrastructure.HTTP.ProductionArchiveTransport
forgeConnection = ConnectionUse
forgeKey = ArchiveServiceKey
forgeLimits = ArchiveLimits
HS
if "$GHC" "${args[@]}" "$probe/ForgeArchive.hs" > "$probe/archive.log" 2>&1; then
  echo 'FAIL: production archive raw lease/key/limits constructors exposed' >&2; exit 1
fi
for constructor in ConnectionUse ArchiveServiceKey ArchiveLimits; do
  grep -q "$constructor" "$probe/archive.log"
done
grep -Eqi 'not in scope|Illegal term-level use' "$probe/archive.log"
echo 'PASS: cannot forge archive raw connection/key/limits constructors'


cat > "$probe/ForgeOriginalExit.hs" <<'HS'
module ForgeOriginalExit where
import Modules.Sync.Cursor
import Modules.Sync.OriginalExit
forgePartial = OriginalExitPartial
forgeClaims = OriginalExitClaims
forgeLimits = OriginalExitLimits
HS
if "$GHC" "${args[@]}" "$probe/ForgeOriginalExit.hs" > "$probe/original-exit.log" 2>&1; then
  echo 'FAIL: original exit raw position/claims/limits constructors exposed' >&2; exit 1
fi
for constructor in OriginalExitPartial OriginalExitClaims OriginalExitLimits; do
  grep -q "$constructor" "$probe/original-exit.log"
done
grep -Eqi 'not in scope|Illegal term-level use' "$probe/original-exit.log"
echo 'PASS: cannot forge original exit raw position/claims/limits constructors'
