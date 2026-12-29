#!/usr/bin/env bash
# Literal test-only endpoint; uses extracted Debian package toolchain from provision-lab.sh. No production config accepted.
set -euo pipefail
cd "$(dirname "$0")/.."
T=/tmp/mt-toolchain
P=$T/usr/lib/postgresql/17/bin
GHC=$T/usr/lib/ghc/bin/ghc
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
# Both compiler paths use the same disposable PostgreSQL fixture and test entry point.
if [[ ${1:-} == --target-stack ]]; then
  shift
  if (($#)); then
    echo 'Target Stack lab uses its fixed complete test sequence.' >&2
    exit 2
  fi
  export STACK_ROOT=/tmp/mt-stack-root
  # Stack will not create its root underneath a directory owned by another user.
  # Create the private, user-owned root explicitly; do not disable its owner check.
  mkdir -p "$STACK_ROOT"
  [[ -O "$STACK_ROOT" && ! -L "$STACK_ROOT" ]] || {
    echo 'Stack root must be an owned directory, not a symlink.' >&2
    exit 1
  }
  chmod 700 "$STACK_ROOT"
  stack=(env -u LD_LIBRARY_PATH /tmp/mt-stack-bin/stack --no-system-ghc --install-ghc --lock-file error-on-write)
  compiler_version=$("${stack[@]}" exec -- ghc --numeric-version)
  [[ $compiler_version == 9.10.3 ]] || { echo "Unexpected target compiler: $compiler_version" >&2; exit 1; }
  printf 'Target compiler: %s\n' "$compiler_version"
  "${stack[@]}" build --test --no-run-tests --jobs 4
  test_command=("${stack[@]}" test --test-arguments '--randomize --seed 731711')
  health_command=("${stack[@]}" exec minimaltype-backend)
else
  # Build via native package set, no Cabal dependency download required.
  mkdir -p /tmp/mt-genesis-build/test /tmp/mt-genesis-build/app
  packages=(-package aeson -package crypton -package memory -package uuid -package postgresql-simple -package attoparsec -package hspec -package async -package QuickCheck)
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -outputdir /tmp/mt-genesis-build/test -Wall -Werror=incomplete-patterns -threaded "${packages[@]}" -L"$T/usr/lib/x86_64-linux-gnu" test/Main.hs -o /tmp/mt-genesis-build/tests
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -outputdir /tmp/mt-genesis-build/app -Wall -threaded -package servant-server -package warp -package aeson -L"$T/usr/lib/x86_64-linux-gnu" app/Main.hs -o /tmp/mt-genesis-build/health
  test_command=(/tmp/mt-genesis-build/tests "$@" +RTS -N2)
  health_command=(/tmp/mt-genesis-build/health)
fi
PGDATA=$(mktemp -d /tmp/mt-genesis-lab.XXXXXX)
cleanup(){ "$P/pg_ctl" -D "$PGDATA" -m immediate -w stop >/dev/null 2>&1 || true; if [[ -n "${health_pid:-}" ]]; then kill "$health_pid" 2>/dev/null || true; fi; rm -rf "$PGDATA"; }
trap cleanup EXIT
"$P/initdb" -D "$PGDATA" -L "$T/usr/share/postgresql/17" --no-locale -E UTF8 --auth-local=trust --auth-host=reject >/dev/null
printf '%s\n' '# synthetic credentials, no remote access' 'host all all 127.0.0.1/32 trust' 'host all all 0.0.0.0/0 reject' 'host all all ::0/0 reject' > "$PGDATA/pg_hba.conf"
"$P/pg_ctl" -D "$PGDATA" -l "$PGDATA/server.log" -o "-k '' -h 127.0.0.1 -p 58717" -w start
psql=("$P/psql" -X -h 127.0.0.1 -p 58717 -v ON_ERROR_STOP=1)
"${psql[@]}" -d postgres -c 'CREATE ROLE genesis_app NOLOGIN NOBYPASSRLS; CREATE ROLE genesis_auth NOLOGIN NOBYPASSRLS; CREATE ROLE mt_app LOGIN NOBYPASSRLS IN ROLE genesis_app; CREATE ROLE mt_auth LOGIN NOBYPASSRLS IN ROLE genesis_auth;'
"${psql[@]}" -d postgres -c 'CREATE DATABASE mt_genesis_lab;'
"${psql[@]}" -d mt_genesis_lab -f migrations/001_core.review.sql
"${psql[@]}" -d mt_genesis_lab -f migrations/002_async_search.sql
"${psql[@]}" -d mt_genesis_lab -f migrations/003_identity_capability.sql
# Exercise nonempty upgrade before applying the immutable reference migration.
"${psql[@]}" -d mt_genesis_lab <<'SQL'
INSERT INTO genesis.accounts(owner_id,sync_seq) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed',1);
INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200',1,now(),convert_to('retained after entitlement','UTF8'),26);
INSERT INTO genesis.session_state(owner_id,session_id,revision) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200',1);
INSERT INTO genesis.changes(owner_id,seq,kind,session_id,resource_revision) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed',1,'archived','00000000-0000-4000-8000-000000005200',1);
INSERT INTO genesis.search_jobs(owner_id,session_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200');
SQL
"${psql[@]}" -d mt_genesis_lab -f migrations/004_archive_reference.sql
"${psql[@]}" -d mt_genesis_lab <<'SQL'
DO $$ BEGIN IF (SELECT archive_seq FROM genesis.originals WHERE owner_id='fba009a3-bdc3-4675-8217-61c259bca6ed') IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'archive migration lost reference'; END IF; END $$;

SQL
"${psql[@]}" -d mt_genesis_lab -f test/fixtures.sql
"${test_command[@]}"
# Actual loopback-only Servant health request; no private HTTP handlers.
"${health_command[@]}" & health_pid=$!
for _ in {1..50}; do if curl -sf http://127.0.0.1:8787/api/health; then break; fi; sleep .1; done
printf '\n'
curl -fsS http://127.0.0.1:8787/api/health | python3 -c 'import json,sys; assert json.load(sys.stdin)=={"status":"ok","mode":"foundation-local-only"}; print("PASS Servant health route")'
