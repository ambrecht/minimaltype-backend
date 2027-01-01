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
  echo 'usage: run-production-candidate-lab.sh [--target-stack] --expected-commit SHA --expected-contract-sha SHA256 -- trusted-driver [args]' >&2
  exit 2
fi
expected_commit=$2
expected_schema=$4
shift 5
driver=("$@")
billing_fixture=()
for arg in "${driver[@]}"; do if [[ "$arg" == --billing ]]; then billing_fixture=(--billing); fi; done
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
  case "$name" in PG*|DATABASE_URL|MT_ALPHA_*|MT_MVP_*|MT_PROD_STAGE_*|MT_MOCK_BILLING_*) unset "$name";; esac
done < <(compgen -e)
T=/tmp/mt-toolchain
P=$T/usr/lib/postgresql/17/bin
GHC=$T/usr/lib/ghc/bin/ghc
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
export PYTHONDONTWRITEBYTECODE=1
OS_USER="$(id -un)"
[[ "$OS_USER" =~ ^[a-zA-Z0-9_-]+$ && "$OS_USER" != prod_stage_entry && "$OS_USER" != prod_stage_bearer && "$OS_USER" != prod_stage_search && "$OS_USER" != prod_stage_mock_billing ]] || fail
DB=mt_genesis_production_stage
state=$(mktemp -d /tmp/mt-production-candidate.XXXXXX)
[[ -d "$state" && -O "$state" && ! -L "$state" ]] || fail
printf 'MINIMALTYPE_PRODUCTION_STAGE_ONLY\n' > "$state/marker"
server_pid=
billing_pid=
probe_state=
db_port=
fixture_ready=false
fault_active=false
cluster_started=false

lab_psql() {
  local db=$1; shift
  [[ "$db" == postgres || "$db" == "$DB" ]] || return 1
  PGPASSWORD="$(cat "$state/admin.password")" "$P/psql" -X -q -w -h 127.0.0.1 -p "$db_port" -U "$OS_USER" -d "$db" -v ON_ERROR_STOP=1 "$@"
}
guard_state() {
  [[ "$state" == /tmp/mt-production-candidate.* && -d "$state" && -O "$state" && ! -L "$state" &&
     "$(realpath "$state")" == "$state" && -f "$state/marker" && -O "$state/marker" && ! -L "$state/marker" &&
     "$(cat "$state/marker")" == MINIMALTYPE_PRODUCTION_STAGE_ONLY ]]
}
verify_datadir() {
  [[ "$(lab_psql postgres -Atc 'SHOW data_directory')" == "$state/cluster" ]]
}
verify_fixture() {
  verify_datadir && [[ "$(lab_psql "$DB" -Atc "SELECT marker||':'||nonce FROM public.prod_stage_marker")" == "MINIMALTYPE_PRODUCTION_STAGE_ONLY:$(cat "$state/nonce")" ]]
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
stop_mock_billing() {
  [[ -n "$billing_pid" ]] || return 0
  if jobs -pr | grep -Fxq "$billing_pid"; then
    kill -TERM "$billing_pid" || return 1
    for _ in {1..100}; do
      if ! jobs -pr | grep -Fxq "$billing_pid"; then break; fi
      sleep .1
    done
    if jobs -pr | grep -Fxq "$billing_pid"; then
      kill -KILL "$billing_pid" || true
      wait "$billing_pid" || true
      billing_pid=
      return 1
    fi
  fi
  wait "$billing_pid"
  local result=$?
  billing_pid=
  return "$result"
}
remove_probe() {
  [[ -z "$probe_state" ]] && return 0
  [[ "$probe_state" == /tmp/mt-production-candidate.* && -d "$probe_state" && -O "$probe_state" && ! -L "$probe_state" &&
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
  stop_mock_billing || result=1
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
          if [[ "$fault_active" == true ]]; then lab_psql "$DB" -c "ALTER ROLE prod_stage_bearer LOGIN" >/dev/null 2>&1 || result=1; fi
          lab_psql "$DB" >"$state/cleanup.log" 2>&1 <<'SQL'
BEGIN;
REVOKE SELECT ON public.prod_stage_marker FROM prod_stage_entry,prod_stage_bearer,prod_stage_app,prod_stage_search;
REVOKE genesis_app,genesis_prod_context_api FROM prod_stage_app;
REVOKE genesis_prod_entry_api,genesis_prod_lifecycle_api FROM prod_stage_entry;
REVOKE genesis_prod_bearer_api FROM prod_stage_bearer;
REVOKE genesis_prod_search_worker FROM prod_stage_search;
DROP ROLE prod_stage_entry,prod_stage_bearer,prod_stage_app,prod_stage_search;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname='prod_stage_mock_billing') THEN
   REVOKE SELECT ON public.prod_stage_marker FROM prod_stage_mock_billing;
   REVOKE genesis_prod_mock_billing_api FROM prod_stage_mock_billing;
   DROP ROLE prod_stage_mock_billing;
 END IF;
END $$;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname IN ('prod_stage_entry','prod_stage_bearer','prod_stage_app','prod_stage_search','prod_stage_mock_billing'))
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
  "${stack[@]}" build minimaltype-backend:exe:minimaltype-production-candidate --jobs 4 >"$state/build.log" 2>&1
  dist=$("${stack[@]}" path --dist-dir)
  binary=$(realpath "$dist/build/minimaltype-production-candidate/minimaltype-production-candidate")
  [[ "$binary" == "$ROOT/.stack-work/"* && -x "$binary" ]] || fail
  server_command=(env -u LD_LIBRARY_PATH "$binary")
else
  mkdir "$state/build"
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -outputdir "$state/build" -Wall -Wcompat -Wincomplete-patterns -Werror -threaded \
    -package aeson -package crypton -package memory -package uuid -package postgresql-simple -package wai -package warp -package http-types -package network -package case-insensitive -package unix -package async -package stm -package postgresql-libpq -package servant-server -package tagged \
    -L"$T/usr/lib/x86_64-linux-gnu" app/ProductionMain.hs -o "$state/harness" >"$state/build.log" 2>&1
  server_command=("$state/harness")
fi
if [[ ${#billing_fixture[@]} == 1 ]]; then
  if [[ "$target_stack" == true ]]; then
    "${stack[@]}" build minimaltype-backend:test:mock-billing-harness --test --no-run-tests --jobs 4 >"$state/mock-billing-build.log" 2>&1
    dist=$("${stack[@]}" path --dist-dir)
    mock_binary=$(realpath "$dist/build/mock-billing-harness/mock-billing-harness")
    [[ "$mock_binary" == "$ROOT/.stack-work/"* && -x "$mock_binary" ]] || fail
    billing_command=(env -u LD_LIBRARY_PATH "$mock_binary")
  else
    mkdir "$state/mock-billing-build"
    "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -outputdir "$state/mock-billing-build" -Wall -Wcompat -Wincomplete-patterns -Werror -threaded \
      -package aeson -package crypton -package memory -package uuid -package postgresql-simple -package wai -package warp -package http-types -package network -package case-insensitive -package unix \
      -L"$T/usr/lib/x86_64-linux-gnu" test/MockBillingHarness.hs -o "$state/mock-billing-harness" >"$state/mock-billing-build.log" 2>&1
    billing_command=("$state/mock-billing-harness")
  fi
fi
echo 'PASS pinned verifier harness built before expiring fixture provisioning'
python3 scripts/production-candidate-fixtures.py generate "$state"
"$P/initdb" -D "$state/cluster" -L "$T/usr/share/postgresql/17" --no-locale -E UTF8 --auth-local=reject --auth-host=scram-sha-256 --pwfile="$state/admin.password" >"$state/init.log" 2>&1
printf '%s\n' 'host mt_genesis_production_stage prod_stage_entry 127.0.0.1/32 scram-sha-256' \
  'host mt_genesis_production_stage prod_stage_bearer 127.0.0.1/32 scram-sha-256' \
  'host mt_genesis_production_stage prod_stage_app 127.0.0.1/32 scram-sha-256' \
  'host mt_genesis_production_stage prod_stage_search 127.0.0.1/32 scram-sha-256' \
  'host mt_genesis_production_stage prod_stage_mock_billing 127.0.0.1/32 scram-sha-256' \
  "host all $OS_USER 127.0.0.1/32 scram-sha-256" 'host all all 127.0.0.1/32 reject' \
  'host all all 0.0.0.0/0 reject' 'host all all ::0/0 reject' > "$state/cluster/pg_hba.conf"
printf "\nmax_connections=12\n" >> "$state/cluster/postgresql.conf"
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
lab_psql postgres -c 'CREATE DATABASE mt_genesis_production_stage;' >>"$state/migrate.log" 2>&1
for migration in "${migration_names[@]}"; do
  verify_datadir || fail
  lab_psql "$DB" -f "migrations/$migration" >>"$state/migrate.log" 2>&1
done
echo 'PASS exact fresh migration manifest applied'
search_fixture=()
live_fixture=()
for arg in "${driver[@]}"; do
  if [[ "$arg" == --search ]]; then search_fixture=(--search); fi
  if [[ "$arg" == --live ]]; then live_fixture=(--live); fi
done
python3 scripts/production-candidate-fixtures.py fixture-sql "$state" "${search_fixture[@]}" "${live_fixture[@]}" "${billing_fixture[@]}"
verify_datadir || fail
lab_psql "$DB" -f "$state/fixture.sql" >>"$state/migrate.log" 2>&1
fixture_ready=true
rm -- "$state/fixture.sql"
verify_fixture || fail
# Exact four synthetic role memberships and freshly allocated loopback ports.
[[ "$(lab_psql "$DB" -Atc "SELECT count(*) FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles u ON u.oid=m.member WHERE (r.rolname,u.rolname) IN (('genesis_prod_entry_api','prod_stage_entry'),('genesis_prod_lifecycle_api','prod_stage_entry'),('genesis_prod_bearer_api','prod_stage_bearer'),('genesis_app','prod_stage_app'),('genesis_prod_context_api','prod_stage_app'),('genesis_prod_search_worker','prod_stage_search')) AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option")" == 6 ]] || fail
entry_port=$(select_restore_port)
archive_port=$(select_restore_port)
[[ "$entry_port" != "$archive_port" && "$entry_port" != "$db_port" && "$archive_port" != "$db_port" ]] || fail
printf '%s\n' "$entry_port" > "$state/http-port"
printf '%s\n' "$archive_port" > "$state/archive-port"
export MT_PROD_STAGE_ENABLE=1 MT_PROD_STAGE_SECRET_DIR="$state" MT_PROD_STAGE_DB_HOST=127.0.0.1 MT_PROD_STAGE_METRICS_INTERVAL_MS=1000
export MT_PROD_STAGE_DB_PORT="$db_port" MT_PROD_STAGE_ENTRY_PORT="$entry_port" MT_PROD_STAGE_ARCHIVE_PORT="$archive_port"
export MT_PROD_STAGE_ENTRY_KEY_ID=stage-entry MT_PROD_STAGE_ARCHIVE_KEY_ID=stage-archive
if [[ ${#live_fixture[@]} == 1 ]]; then export MT_PROD_STAGE_LIVE_TEST_ENABLE=1; fi
# Both actual listeners must prove their scoped keys/host. Port collisions fail
# closed; the trusted child is never given an unverified endpoint.
"${server_command[@]}" >"$state/server.log" 2>&1 &
server_pid=$!
for _ in {1..150}; do
  jobs -pr | grep -Fxq "$server_pid" || fail
  if python3 scripts/production-candidate-fixtures.py readiness "$state" >"$state/probe.log" 2>&1; then break; fi
  sleep .1
done
python3 scripts/production-candidate-fixtures.py readiness "$state" || fail
jobs -pr | grep -Fxq "$server_pid" || fail
if [[ ${#billing_fixture[@]} == 1 ]]; then
  mock_port=$(select_restore_port)
  [[ "$mock_port" != "$entry_port" && "$mock_port" != "$archive_port" && "$mock_port" != "$db_port" ]] || fail
  printf '%s\n' "$mock_port" > "$state/mock-billing-port"
  MT_MOCK_BILLING_ENABLE=1 MT_MOCK_BILLING_DIR="$state" MT_MOCK_BILLING_DB_PORT="$db_port" MT_MOCK_BILLING_HTTP_PORT="$mock_port"     "${billing_command[@]}" >"$state/mock-billing.log" 2>&1 &
  billing_pid=$!
  for _ in {1..100}; do
    jobs -pr | grep -Fxq "$billing_pid" || fail
    if python3 scripts/production-candidate-fixtures.py mock-billing-ready "$state" >"$state/mock-billing-probe.log" 2>&1; then break; fi
    sleep .1
  done
  python3 scripts/production-candidate-fixtures.py mock-billing-ready "$state" || fail
  jobs -pr | grep -Fxq "$billing_pid" || fail
  echo 'PASS independent private mock billing listener ready (no production wiring)'
fi
python3 scripts/production-candidate-fixtures.py descriptor "$state" "$expected_commit" "$expected_schema" "$schema"
echo 'PASS actual candidate entry+archive listeners and private descriptor ready'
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
if [[ ${#billing_fixture[@]} == 1 ]]; then stop_mock_billing || fail; fi
verify_source_pin || fail
verify_fixture || fail
if [[ ${#search_fixture[@]} == 1 ]]; then
  for _ in {1..100}; do
    [[ "$(lab_psql "$DB" -Atc "SELECT count(*) FROM genesis.search_jobs WHERE state<>'indexed'")" == 0 ]] && break
    sleep .1
  done
  [[ "$(lab_psql "$DB" -Atc "SELECT count(*) FROM genesis.search_jobs WHERE state<>'indexed'")" == 0 ]] || fail
  # The worker role has no lookup/receipt/manuscript mutation access. A real
  # SCRAM worker connection sees zero sources before/after an owner txn,
  # and never sees the other owner under the first owner's GUC.
  PGPASSWORD="$(cat "$state/prod_search.password")" "$P/psql" -X -q -w -h 127.0.0.1 -p "$db_port" -U prod_stage_search -d "$DB" -v ON_ERROR_STOP=1 >"$state/search-role.log" 2>&1 <<'SQL'
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM genesis.originals) THEN RAISE EXCEPTION 'worker unscoped source read'; END IF;
END $$;
BEGIN;
SELECT set_config('app.owner_id','00000000-0000-4000-8000-000000003001',true);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM genesis.originals WHERE owner_id<>genesis.current_owner()) THEN RAISE EXCEPTION 'worker foreign source read'; END IF;
 IF NOT EXISTS(SELECT 1 FROM genesis.originals) THEN RAISE EXCEPTION 'worker actual own scope missing'; END IF;
 BEGIN
   UPDATE genesis.originals SET original_utf8=decode('78','hex') WHERE FALSE;
   RAISE EXCEPTION 'worker modified original authority';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
COMMIT;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM genesis.originals) THEN RAISE EXCEPTION 'worker retained owner context'; END IF;
END $$;
SQL
  echo 'PASS actual worker SCRAM scoped source and original-write denial'
  # Stop and join actual listeners/worker; a queued derived rebuild survives
  # shutdown and is processed only after restarting the same exact candidate.
  stop_server || fail
  verify_fixture || fail
  [[ "$(lab_psql "$DB" -Atc "SELECT count(*) FROM pg_stat_activity WHERE usename='prod_stage_search' AND datname=current_database()")" == 0 ]] || fail
  lab_psql "$DB" -c "UPDATE genesis.search_jobs SET state='pending',attempts=0,next_attempt_at=clock_timestamp(),last_error=NULL WHERE owner_id='00000000-0000-4000-8000-000000003002' AND session_id='00000000-0000-4000-8000-000000000002'" >/dev/null
  [[ "$(lab_psql "$DB" -Atc "SELECT count(*) FROM genesis.search_jobs WHERE state='pending'")" == 1 ]] || fail
  "${server_command[@]}" >"$state/server.log" 2>&1 &
  server_pid=$!
  for _ in {1..150}; do
    jobs -pr | grep -Fxq "$server_pid" || fail
    if python3 scripts/production-candidate-fixtures.py readiness "$state" >"$state/probe.log" 2>&1 &&
       [[ "$(lab_psql "$DB" -Atc "SELECT count(*) FROM genesis.search_jobs WHERE state<>'indexed'")" == 0 ]]; then break; fi
    sleep .1
  done
  python3 scripts/production-candidate-fixtures.py readiness "$state" || fail
  [[ "$(lab_psql "$DB" -Atc "SELECT count(*) FROM genesis.search_jobs WHERE state<>'indexed'")" == 0 ]] || fail
  echo 'PASS actual worker stopped with zero connections and resumed a durable derived job after restart'
fi
python3 scripts/production-candidate-fixtures.py report-sql "$state"
lab_psql "$DB" -f "$state/admin-verify.sql" >"$state/admin-evidence.log" 2>&1
# Independent actual narrow SCRAM bearer lookup from private report digests.
PGPASSWORD="$(cat "$state/prod_bearer.password")" "$P/psql" -X -q -w -h 127.0.0.1 -p "$db_port" -U prod_stage_bearer -d "$DB" -v ON_ERROR_STOP=1 -f "$state/bearer-verify.sql" >"$state/bearer-evidence.log" 2>&1
# Real synthetic role outage and recovery, after independent child evidence.
# Never touch another database or process; verify owned cluster/nonce first.
verify_fixture || fail
fault_active=true
lab_psql "$DB" >"$state/fault.log" 2>&1 <<'SQL'
ALTER ROLE prod_stage_bearer NOLOGIN;
SELECT pg_terminate_backend(pid) FROM pg_stat_activity
 WHERE datname=current_database() AND usename='prod_stage_bearer' AND pid<>pg_backend_pid();
SQL
for _ in {1..100}; do
  if python3 scripts/production-candidate-fixtures.py readiness-unavailable "$state" >"$state/fault-probe.log" 2>&1 && python3 scripts/production-candidate-fixtures.py metrics "$state" unavailable >"$state/fault-metrics.log" 2>&1; then break; fi
  sleep .1
done
python3 scripts/production-candidate-fixtures.py readiness-unavailable "$state" || fail
python3 scripts/production-candidate-fixtures.py metrics "$state" unavailable || fail
verify_fixture || fail
lab_psql "$DB" -c 'ALTER ROLE prod_stage_bearer LOGIN' >>"$state/fault.log" 2>&1
fault_active=false
for _ in {1..100}; do
  if python3 scripts/production-candidate-fixtures.py readiness "$state" >"$state/recovery-probe.log" 2>&1 && python3 scripts/production-candidate-fixtures.py metrics "$state" recovered >"$state/recovery-metrics.log" 2>&1; then break; fi
  sleep .1
done
python3 scripts/production-candidate-fixtures.py readiness "$state" || fail
python3 scripts/production-candidate-fixtures.py metrics "$state" recovered || fail
verify_fixture || fail
lab_psql "$DB" -f "$state/admin-verify.sql" >"$state/post-fault-evidence.log" 2>&1
echo 'PASS actual reserved bearer-role outage: authenticated readiness 503, redacted alert, role recovery/ready alert and independent retained data'
echo "PASS isolated verifier exact source $expected_commit contract $expected_schema; independent committed synthetic owner/credential/grant/marker/ticket and bearer digest evidence"
# Summary contains only validated fixed kind and integer counts.
cat "$state/summary.json"
echo
