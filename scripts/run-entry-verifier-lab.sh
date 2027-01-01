#!/usr/bin/env bash
# Explicit trusted-local-driver harness. No production service/config accepted.
# Child output and synthetic credentials are private ephemeral state only.
set +x
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
ROOT="$(pwd -P)"
target_stack=false
if [[ ${1:-} == --target-stack ]]; then target_stack=true; shift; fi
if [[ $# -lt 6 || $1 != --expected-commit || $3 != --expected-contract-sha || $5 != -- ]]; then
  echo 'usage: run-entry-verifier-lab.sh [--target-stack] --expected-commit SHA --expected-contract-sha SHA256 -- trusted-driver [args]' >&2
  exit 2
fi
expected_commit=$2
expected_schema=$4
shift 5
driver=("$@")
fail() { echo 'Isolated verifier harness rejected or blocked; no production action.' >&2; exit 1; }
[[ "$expected_commit" =~ ^[a-f0-9]{40}$ && "$expected_schema" =~ ^[a-f0-9]{64}$ ]] || fail
schema="$ROOT/contracts/internal-production-entry-v1.schema.json"
verify_source_pin() {
  [[ "$(git rev-parse HEAD)" == "$expected_commit" && -z "$(git status --porcelain --untracked-files=all)" &&
     -f "$schema" && ! -L "$schema" && "$(sha256sum "$schema" | cut -d' ' -f1)" == "$expected_schema" ]]
}
verify_source_pin || fail
(cd contracts && sha256sum --strict -c internal-production-entry-v1.sha256)
echo 'PASS exact clean verifier harness source and machine DTO pins'
# Driver is an explicitly selected trusted local executable; no eval or shell
# interpretation. This is not a sandbox against a malicious same-user driver.
driver_bin=$(command -v "${driver[0]}") || fail
driver_bin=$(realpath "$driver_bin") || fail
[[ -f "$driver_bin" && -x "$driver_bin" ]] || fail
driver[0]=$driver_bin

# Ignore all ambient libpq/service/database config; every connection below
# is to the newly allocated, verified, loopback-only synthetic cluster.
while IFS= read -r name; do
  case "$name" in PG*|DATABASE_URL|MT_ALPHA_*|MT_MVP_*) unset "$name";; esac
done < <(compgen -e)
T=/tmp/mt-toolchain
P=$T/usr/lib/postgresql/17/bin
GHC=$T/usr/lib/ghc/bin/ghc
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
export PYTHONDONTWRITEBYTECODE=1
OS_USER="$(id -un)"
[[ "$OS_USER" =~ ^[a-zA-Z0-9_-]+$ && "$OS_USER" != mt_entry_verifier && "$OS_USER" != mt_entry_verifier_bearer ]] || fail
DB=mt_genesis_entry_verifier
state=$(mktemp -d /tmp/mt-entry-verifier.XXXXXX)
[[ -d "$state" && -O "$state" && ! -L "$state" ]] || fail
printf 'GENESIS_SYNTHETIC_ENTRY_VERIFIER_ONLY\n' > "$state/marker"
server_pid=
probe_state=
db_port=
fixture_ready=false
cluster_started=false

lab_psql() {
  local db=$1; shift
  [[ "$db" == postgres || "$db" == "$DB" ]] || return 1
  PGPASSWORD="$(cat "$state/admin.password")" "$P/psql" -X -q -w -h 127.0.0.1 -p "$db_port" -U "$OS_USER" -d "$db" -v ON_ERROR_STOP=1 "$@"
}
guard_state() {
  [[ "$state" == /tmp/mt-entry-verifier.* && -d "$state" && -O "$state" && ! -L "$state" &&
     "$(realpath "$state")" == "$state" && -f "$state/marker" && -O "$state/marker" && ! -L "$state/marker" &&
     "$(cat "$state/marker")" == GENESIS_SYNTHETIC_ENTRY_VERIFIER_ONLY ]]
}
verify_datadir() {
  [[ "$(lab_psql postgres -Atc 'SHOW data_directory')" == "$state/cluster" ]]
}
verify_fixture() {
  verify_datadir && [[ "$(lab_psql "$DB" -Atc "SELECT marker||':'||nonce FROM public.verifier_lab_marker")" == "GENESIS_SYNTHETIC_ENTRY_VERIFIER_ONLY:$(cat "$state/nonce")" ]]
}
stop_server() {
  if [[ -z "$server_pid" ]]; then return 0; fi
  if jobs -pr | grep -Fxq "$server_pid"; then
    kill -TERM "$server_pid" || return 1
    for _ in {1..100}; do
      if ! jobs -pr | grep -Fxq "$server_pid"; then break; fi
      sleep .1
    done
    if jobs -pr | grep -Fxq "$server_pid"; then
      kill -KILL "$server_pid" || true
      wait "$server_pid" || true
      server_pid=
      return 1
    fi
  fi
  wait "$server_pid"
  local result=$?
  server_pid=
  return "$result"
}
remove_probe() {
  [[ -z "$probe_state" ]] && return 0
  [[ "$probe_state" == /tmp/mt-entry-verifier.* && -d "$probe_state" && -O "$probe_state" && ! -L "$probe_state" &&
     "$(realpath "$probe_state")" == "$probe_state" && -f "$probe_state/probe-cleanup-marker" && -O "$probe_state/probe-cleanup-marker" &&
     ! -L "$probe_state/probe-cleanup-marker" && "$(cat "$probe_state/probe-cleanup-marker")" == GENESIS_SYNTHETIC_ENTRY_VERIFIER_GUARD_PROBE ]] || return 1
  rm -rf -- "$probe_state" || return 1
  [[ ! -e "$probe_state" ]] || return 1
  probe_state=
}
cleanup() {
  local result=$? safe=true removed=false
  trap - EXIT INT TERM
  set +e
  if ! guard_state; then echo 'Refused unverified synthetic cleanup.' >&2; exit 1; fi
  stop_server || result=1
  remove_probe || result=1
  # If interrupted while the dynamic start helper returned, identify our
  # own allocated cluster via its own pid-file datadir and actual SQL probe.
  if [[ "$cluster_started" == false && -f "$state/cluster/postmaster.pid" && ! -L "$state/cluster/postmaster.pid" ]]; then
    db_port=$(sed -n '4p' "$state/cluster/postmaster.pid")
    if [[ "$db_port" =~ ^[0-9]{1,5}$ && "$(sed -n '2p' "$state/cluster/postmaster.pid")" == "$state/cluster" ]] && verify_datadir >/dev/null 2>&1; then
      cluster_started=true
    else
      safe=false
      result=1
    fi
  fi
  if [[ "$cluster_started" == true ]]; then
    if ! verify_datadir >/dev/null 2>&1; then
      # Never stop any other listener or delete unverified cluster.
      if "$P/pg_ctl" -D "$state/cluster" status >/dev/null 2>&1; then safe=false; fi
      result=1
    else
      if [[ "$fixture_ready" == true ]]; then
        if verify_fixture >/dev/null 2>&1; then
          lab_psql "$DB" >"$state/cleanup.log" 2>&1 <<'SQL'
BEGIN;
REVOKE SELECT ON public.verifier_lab_marker FROM mt_entry_verifier,mt_entry_verifier_bearer;
REVOKE genesis_prod_entry_api FROM mt_entry_verifier;
REVOKE genesis_prod_bearer_api FROM mt_entry_verifier_bearer;
DROP ROLE mt_entry_verifier,mt_entry_verifier_bearer;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname IN ('mt_entry_verifier','mt_entry_verifier_bearer'))
    OR EXISTS(SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid OR r.oid=m.member WHERE r.rolname LIKE 'genesis_prod_%')
 THEN RAISE EXCEPTION 'synthetic verifier role cleanup incomplete'; END IF;
END $$;
COMMIT;
SQL
          if [[ $? != 0 ]]; then result=1; else echo 'PASS isolated verifier role cleanup, zero production group members'; fi
        else
          result=1
        fi
      fi
      "$P/pg_ctl" -D "$state/cluster" -m fast -w stop >"$state/stop.log" 2>&1 || { safe=false; result=1; }
    fi
  fi
  if [[ -e "$state/cluster/postmaster.pid" ]]; then safe=false; result=1; fi
  if [[ "$safe" == true ]] && guard_state; then
    # Only the fresh marked state from mktemp, not user/browser/real DB files.
    if rm -rf -- "$state" && [[ ! -e "$state" ]]; then removed=true; else result=1; fi
  else
    echo 'Isolated verifier cleanup blocked; private fixture retained for local inspection.' >&2
    result=1
  fi
  if [[ "$removed" == true ]]; then echo 'PASS isolated verifier listener/cluster shutdown and private fixture removal'; fi
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
guard_state || fail

# Existing migration bundle and collision-only bounded dynamic PostgreSQL port.
source scripts/lab-migrations.sh
load_lab_migration_manifest
source scripts/restore-lab-listener.sh
# Build before issuing expiring grants or starting the disposable DB.
if [[ "$target_stack" == true ]]; then
  export STACK_ROOT=/tmp/mt-stack-root
  stack=(env -u LD_LIBRARY_PATH /tmp/mt-stack-bin/stack --no-system-ghc --install-ghc --lock-file error-on-write)
  [[ "$("${stack[@]}" exec -- ghc --numeric-version)" == 9.10.3 ]] || fail
  "${stack[@]}" build --test --no-run-tests --jobs 4 >"$state/build.log" 2>&1
  dist=$("${stack[@]}" path --dist-dir)
  binary=$(realpath "$dist/build/entry-verifier-harness/entry-verifier-harness")
  [[ "$binary" == "$ROOT/.stack-work/"* && -x "$binary" ]] || fail
  server_command=(env -u LD_LIBRARY_PATH "$binary")
else
  mkdir "$state/build"
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -outputdir "$state/build" -Wall -Wcompat -Wincomplete-patterns -Werror -threaded \
    -package aeson -package crypton -package memory -package uuid -package postgresql-simple -package wai -package warp -package http-types -package network -package case-insensitive -package unix \
    -L"$T/usr/lib/x86_64-linux-gnu" test/EntryVerifierHarness.hs -o "$state/harness" >"$state/build.log" 2>&1
  server_command=("$state/harness")
fi
echo 'PASS pinned verifier harness built before expiring fixture provisioning'
python3 scripts/entry-verifier-lab-fixtures.py generate "$state"
"$P/initdb" -D "$state/cluster" -L "$T/usr/share/postgresql/17" --no-locale -E UTF8 --auth-local=reject --auth-host=scram-sha-256 --pwfile="$state/admin.password" >"$state/init.log" 2>&1
printf '%s\n' 'host mt_genesis_entry_verifier mt_entry_verifier 127.0.0.1/32 scram-sha-256' \
  'host mt_genesis_entry_verifier mt_entry_verifier_bearer 127.0.0.1/32 scram-sha-256' \
  "host all $OS_USER 127.0.0.1/32 scram-sha-256" 'host all all 127.0.0.1/32 reject' \
  'host all all 0.0.0.0/0 reject' 'host all all ::0/0 reject' > "$state/cluster/pg_hba.conf"
db_port=$(PGPASSWORD="$(cat "$state/admin.password")" start_synthetic_restore_listener "$P" "$state/cluster" "$state" "$OS_USER" 2>"$state/cluster-start.log")
cluster_started=true
[[ "$db_port" =~ ^[0-9]{1,5}$ ]] && verify_datadir || fail
printf '%s\n' "$db_port" > "$state/db-port"
echo 'PASS fresh dynamic synthetic PostgreSQL cluster identity'
# Independent wrong-password admin attempt must fail; no TCP trust escape.
if PGPASSWORD="$(printf '%064d' 0)" "$P/psql" -X -q -w -h 127.0.0.1 -p "$db_port" -U "$OS_USER" -d postgres -v ON_ERROR_STOP=1 -c 'SELECT 1' >"$state/admin-wrong-password.log" 2>&1; then fail; fi
[[ "$(lab_psql postgres -Atc "SELECT count(*) FROM pg_hba_file_rules WHERE type LIKE 'host%' AND auth_method='trust'")" == 0 ]] || fail
echo 'PASS admin TCP SCRAM required, wrong password refused, zero host trust rules'

lab_psql postgres -c 'CREATE ROLE genesis_app NOLOGIN NOBYPASSRLS; CREATE ROLE genesis_auth NOLOGIN NOBYPASSRLS;' >"$state/migrate.log" 2>&1
lab_psql postgres -c 'CREATE DATABASE mt_genesis_entry_verifier;' >>"$state/migrate.log" 2>&1
for migration in "${migration_names[@]}"; do
  verify_datadir || fail
  lab_psql "$DB" -f "migrations/$migration" >>"$state/migrate.log" 2>&1
done
echo 'PASS exact fresh migration manifest applied'
python3 scripts/entry-verifier-lab-fixtures.py fixture-sql "$state"
verify_datadir || fail
lab_psql "$DB" -f "$state/fixture.sql" >>"$state/migrate.log" 2>&1
fixture_ready=true
rm -- "$state/fixture.sql"
verify_fixture || fail
# Exact two role memberships and no other production edges, before exposing
# descriptor. Entry, bearer and operator all require synthetic SCRAM.
[[ "$(lab_psql "$DB" -Atc "SELECT count(*) FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles u ON u.oid=m.member WHERE (r.rolname,u.rolname) IN (('genesis_prod_entry_api','mt_entry_verifier'),('genesis_prod_bearer_api','mt_entry_verifier_bearer')) AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option")" == 2 ]] || fail
[[ "$(lab_psql "$DB" -Atc "SELECT count(*) FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid OR r.oid=m.member WHERE r.rolname LIKE 'genesis_prod_%'")" == 2 ]] || fail

echo 'PASS guarded synthetic preauthorization and two narrow SCRAM role edges'
# Actual negative server startup guards in a second private test-probe
# directory; no endpoint opens for invalid marker/nonce/entry password.
probe_state=$(mktemp -d /tmp/mt-entry-verifier.XXXXXX)
printf 'GENESIS_SYNTHETIC_ENTRY_VERIFIER_GUARD_PROBE\n' > "$probe_state/probe-cleanup-marker"
for file in db-port entry.password entry.key nonce; do install -m 600 "$state/$file" "$probe_state/$file"; done
probe_refusal() {
  local status
  if timeout --signal=TERM --kill-after=2s 6 "${server_command[@]}" "$probe_state" >"$probe_state/refusal.log" 2>&1; then fail; else status=$?; fi
  [[ "$status" != 124 && "$status" != 137 && ! -e "$probe_state/http-port" ]] || fail
}
printf 'INVALID_SYNTHETIC_PROBE_MARKER\n' > "$probe_state/marker"
probe_refusal
install -m 600 "$state/marker" "$probe_state/marker"
printf '%064d\n' 0 > "$probe_state/nonce"
if cmp -s "$state/nonce" "$probe_state/nonce"; then printf '%064d\n' 1 > "$probe_state/nonce"; fi
probe_refusal
install -m 600 "$state/nonce" "$probe_state/nonce"
printf '%064d\n' 0 > "$probe_state/entry.password"
if cmp -s "$state/entry.password" "$probe_state/entry.password"; then printf '%064d\n' 1 > "$probe_state/entry.password"; fi
probe_refusal
remove_probe || fail
echo 'PASS actual invalid marker, wrong nonce and wrong entry SCRAM password refuse listener startup'
"${server_command[@]}" "$state" >"$state/server.log" 2>&1 &
server_pid=$!
for _ in {1..100}; do
  if [[ -s "$state/http-port" ]]; then break; fi
  jobs -pr | grep -Fxq "$server_pid" || fail
  sleep .1
done
[[ -s "$state/http-port" && "$(cat "$state/http-port")" =~ ^[0-9]{1,5}$ && "$(cat "$state/http-port")" != "$db_port" ]] || fail
python3 scripts/entry-verifier-lab-fixtures.py descriptor "$state" "$expected_commit" "$expected_schema" "$schema"
echo 'PASS dedicated synthetic entry listener and private descriptor ready'
# Only explicit trusted test command. No ambient DB credentials, wallet,
# browser secrets or production configuration. Bounded private output/time.
if ! (
  ulimit -c 0
  exec env -i PATH="$PATH" HOME="$HOME" LANG=C.UTF-8 TZ=UTC CI=true NODE_ENV=test PYTHONDONTWRITEBYTECODE=1 \
    MT_ENTRY_VERIFIER_DESCRIPTOR="$state/descriptor.json" MT_ENTRY_VERIFIER_REPORT="$state/report.json" \
    timeout --signal=TERM --kill-after=5s 600 "${driver[@]}"
) 2>&1 | head -c 2097152 >"$state/child-output.log"; then
  fail
fi
echo 'PASS trusted local child exited zero; verifying actual committed evidence'
verify_source_pin || fail
verify_fixture || fail
python3 scripts/entry-verifier-lab-fixtures.py report-sql "$state"
lab_psql "$DB" -f "$state/admin-verify.sql" >"$state/admin-evidence.log" 2>&1
# Independent actual narrow SCRAM bearer lookup from private report digests.
PGPASSWORD="$(cat "$state/bearer.password")" "$P/psql" -X -q -w -h 127.0.0.1 -p "$db_port" -U mt_entry_verifier_bearer -d "$DB" -v ON_ERROR_STOP=1 -f "$state/bearer-verify.sql" >"$state/bearer-evidence.log" 2>&1
echo "PASS isolated verifier exact source $expected_commit contract $expected_schema; independent committed synthetic owner/credential/grant/marker/ticket and bearer digest evidence"
# Summary contains only validated fixed kind and integer counts.
cat "$state/summary.json"
echo
