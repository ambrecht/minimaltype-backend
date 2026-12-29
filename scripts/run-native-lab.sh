#!/usr/bin/env bash
# Literal test-only endpoint; uses extracted Debian package toolchain from provision-lab.sh. No production config accepted.
set -euo pipefail
cd "$(dirname "$0")/.."
T=/tmp/mt-toolchain
P=$T/usr/lib/postgresql/17/bin
GHC=$T/usr/lib/ghc/bin/ghc
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
# Build via native package set, no Cabal dependency download required.
mkdir -p /tmp/mt-genesis-build/test /tmp/mt-genesis-build/app
packages=(-package aeson -package crypton -package memory -package uuid -package postgresql-simple -package attoparsec -package hspec -package async)
"$GHC" -B"$T/usr/lib/ghc/lib" -isrc -outputdir /tmp/mt-genesis-build/test -Wall -Werror=incomplete-patterns -threaded "${packages[@]}" -L"$T/usr/lib/x86_64-linux-gnu" test/Main.hs -o /tmp/mt-genesis-build/tests
"$GHC" -B"$T/usr/lib/ghc/lib" -isrc -outputdir /tmp/mt-genesis-build/app -Wall -threaded -package servant-server -package warp -package aeson -L"$T/usr/lib/x86_64-linux-gnu" app/Main.hs -o /tmp/mt-genesis-build/health
PGDATA=$(mktemp -d /tmp/mt-genesis-lab.XXXXXX)
cleanup(){ "$P/pg_ctl" -D "$PGDATA" -m immediate -w stop >/dev/null 2>&1 || true; if [[ -n "${health_pid:-}" ]]; then kill "$health_pid" 2>/dev/null || true; fi; rm -rf "$PGDATA"; }
trap cleanup EXIT
"$P/initdb" -D "$PGDATA" -L "$T/usr/share/postgresql/17" --no-locale -E UTF8 --auth-local=trust --auth-host=reject >/dev/null
printf '%s\n' '# synthetic credentials, no remote access' 'host all all 127.0.0.1/32 trust' 'host all all 0.0.0.0/0 reject' 'host all all ::0/0 reject' > "$PGDATA/pg_hba.conf"
"$P/pg_ctl" -D "$PGDATA" -l "$PGDATA/server.log" -o "-k '' -h 127.0.0.1 -p 58717" -w start
psql=("$P/psql" -X -h 127.0.0.1 -p 58717 -v ON_ERROR_STOP=1)
"${psql[@]}" -d postgres -c 'CREATE ROLE genesis_app NOLOGIN NOBYPASSRLS; CREATE ROLE genesis_auth NOLOGIN NOBYPASSRLS; CREATE ROLE mt_app LOGIN NOBYPASSRLS IN ROLE genesis_app;'
"${psql[@]}" -d postgres -c 'CREATE DATABASE mt_genesis_lab;'
"${psql[@]}" -d mt_genesis_lab -f migrations/001_core.review.sql
"${psql[@]}" -d mt_genesis_lab <<'SQL'
CREATE TABLE public.lab_marker(marker text NOT NULL); INSERT INTO public.lab_marker VALUES ('GENESIS_SYNTHETIC_LAB_ONLY'); GRANT SELECT ON public.lab_marker TO genesis_app;
INSERT INTO genesis.accounts(owner_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ee'),('fba009a3-bdc3-4675-8217-61c259bca6ef');
INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until) SELECT owner_id,'cloud_sync',now()+interval '1 day' FROM genesis.accounts;
INSERT INTO genesis.purged_sessions(owner_id,session_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ee','00000000-0000-4000-8000-000000000900');
INSERT INTO genesis.purged_operations(owner_id,operation_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ee','11111111-1111-4111-8111-000000000901');
CREATE FUNCTION genesis.lab_fail_receipt() RETURNS trigger LANGUAGE plpgsql AS $$BEGIN IF NEW.operation_id='11111111-1111-4111-8111-000000000999' THEN RAISE EXCEPTION 'synthetic rollback'; END IF; RETURN NEW; END$$;
CREATE TRIGGER lab_fail_receipt BEFORE INSERT ON genesis.operation_receipts FOR EACH ROW EXECUTE FUNCTION genesis.lab_fail_receipt();
SQL
/tmp/mt-genesis-build/tests +RTS -N2
# Actual loopback-only Servant health request; no private HTTP handlers.
/tmp/mt-genesis-build/health & health_pid=$!
for _ in {1..50}; do if curl -sf http://127.0.0.1:8787/api/health; then break; fi; sleep .1; done
printf '\n'
curl -fsS http://127.0.0.1:8787/api/health | python -c 'import json,sys; assert json.load(sys.stdin)=={"status":"ok","mode":"foundation-local-only"}; print("PASS Servant health route")'
