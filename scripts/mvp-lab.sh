#!/usr/bin/env bash
# Persistent synthetic-only development instance. No remote database or deploy.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
ROOT="$(pwd -P)"
T=/tmp/mt-toolchain
P="$T/usr/lib/postgresql/17/bin"
GHC="$T/usr/lib/ghc/bin/ghc"
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
STATE="$ROOT/.mvp-lab"
# Acceptance has its own new marked state, never resets the founder's lab.
if [[ -n "${MT_MVP_TEST_INSTANCE:-}" ]]; then
  [[ "$MT_MVP_TEST_INSTANCE" =~ ^test-[0-9a-f-]{36}$ ]] || { echo 'Invalid synthetic instance name.' >&2; exit 1; }
  mkdir -p "$ROOT/.mvp-lab-tests"
  [[ -O "$ROOT/.mvp-lab-tests" && ! -L "$ROOT/.mvp-lab-tests" ]] || exit 1
  chmod 700 "$ROOT/.mvp-lab-tests"
  STATE="$ROOT/.mvp-lab-tests/$MT_MVP_TEST_INSTANCE"
fi
DB=mt_genesis_mvp_lab
PORT=${MT_MVP_DB_PORT:-58718}
HTTP_PORT=${MT_MVP_HTTP_PORT:-8788}
valid_port() { [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#$1 >= 1024 && 10#$1 <= 65535 )); }
valid_port "$PORT" && valid_port "$HTTP_PORT" && [[ "$PORT" != "$HTTP_PORT" ]] || { echo "Invalid distinct local ports." >&2; exit 2; }
OS_USER="$(id -un)"
[[ "$STATE" =~ ^[a-zA-Z0-9/._-]+$ && "$OS_USER" =~ ^[a-zA-Z0-9_-]+$ ]] || { echo 'Unsupported local path/user.' >&2; exit 1; }
marker=MINIMALTYPE_MVP_LAB_ONLY

refuse() { echo 'Refusing non-MVP or interrupted local state; inspect without deleting.' >&2; exit 1; }
guard() {
  [[ -d "$STATE" && -O "$STATE" && ! -L "$STATE" && -f "$STATE/marker" && ! -L "$STATE/marker" &&
      $(cat "$STATE/marker") == "$marker" && -d "$STATE/pgdata" && ! -L "$STATE/pgdata" &&
      -d "$STATE/mailbox" && ! -L "$STATE/mailbox" &&
      -f "$STATE/rate.key" && ! -L "$STATE/rate.key" && -f "$STATE/cursor.key" && ! -L "$STATE/cursor.key" &&
      -f "$STATE/admin.password" && ! -L "$STATE/admin.password" &&
      -f "$STATE/mvp_app.password" && ! -L "$STATE/mvp_app.password" &&
      -f "$STATE/mvp_auth.password" && ! -L "$STATE/mvp_auth.password" ]] || refuse
  [[ $(stat -c %a "$STATE") == 700 && $(stat -c %a "$STATE/mailbox") == 700 ]] || refuse
  local file
  for file in admin.password mvp_app.password mvp_auth.password rate.key cursor.key; do
    [[ -O "$STATE/$file" && $(stat -c %a "$STATE/$file") == 600 ]] || refuse
  done
}
# Lifecycle commands serialize per owned state, including initial creation.
acquire_lifecycle() {
  local lock="$STATE.lock"
  [[ ! -L "$lock" && ( ! -e "$lock" || ( -f "$lock" && -O "$lock" ) ) ]] || refuse
  exec 9>"$lock"
  if ! flock -n 9; then echo 'MVP lifecycle already active for this instance.' >&2; exit 1; fi
}
instance_identity() {
  guard
  [[ -f "$STATE/instance.id" && -O "$STATE/instance.id" && ! -L "$STATE/instance.id" &&
     $(stat -c %a "$STATE/instance.id") == 600 ]] || refuse
  local identity
  identity=$(cat "$STATE/instance.id")
  [[ "$identity" =~ ^[0-9a-f]{64}$ ]] || refuse
  printf '%s\n' "$identity"
}
ensure_instance_identity() {
  guard
  # Additive upgrade of previously initialized, marked local states.
  if [[ ! -e "$STATE/instance.id" && ! -L "$STATE/instance.id" ]]; then
    local temporary
    temporary=$(mktemp "$STATE/instance.XXXXXX")
    od -An -v -tx1 -N32 /dev/urandom | tr -d ' \n' > "$temporary"
    printf '\n' >> "$temporary"
    mv -T "$temporary" "$STATE/instance.id"
  fi
  instance_identity >/dev/null
}
database_owned=false
service_pid=
stop_owned_database() {
  if [[ "$database_owned" == true ]] && "$P/pg_ctl" -D "$STATE/pgdata" status >/dev/null 2>&1; then
    "$P/pg_ctl" -D "$STATE/pgdata" -m fast -w stop 9>&-
  fi
}
cleanup_lifecycle() {
  local result=$?
  trap - EXIT INT TERM
  if [[ -n "$service_pid" ]]; then
    kill -TERM "$service_pid" 2>/dev/null || true
    wait "$service_pid" || result=1
  fi
  stop_owned_database || result=1
  exit "$result"
}
begin_lifecycle() {
  acquire_lifecycle
  trap cleanup_lifecycle EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}
admin() {
  guard
  PGPASSWORD="$(cat "$STATE/admin.password")" "$P/psql" -X -h 127.0.0.1 -p "$PORT" -U "$OS_USER" -v ON_ERROR_STOP=1 "$@"
}
guard_database() {
  [[ $(admin -d "$DB" -Atc "SELECT marker FROM public.mvp_marker WHERE marker='$marker'") == "$marker" ]] || refuse
  [[ $(admin -d "$DB" -Atc 'SHOW data_directory') == "$STATE/pgdata" ]] || refuse
}
start_database() {
  guard
  if ! "$P/pg_ctl" -D "$STATE/pgdata" status >/dev/null 2>&1; then
    database_owned=true
    "$P/pg_ctl" -D "$STATE/pgdata" -l "$STATE/postgres.log" -o "-h 127.0.0.1 -k '' -p $PORT" -w start 9>&-
  fi
}
initialize() {
  if [[ ! -e "$STATE" ]]; then
    mkdir -m 700 "$STATE"
    mkdir -m 700 "$STATE/mailbox" "$STATE/build"
    for role in admin mvp_app mvp_auth; do
      od -An -v -tx1 -N32 /dev/urandom | tr -d ' \n' > "$STATE/$role.password"
      printf '\n' >> "$STATE/$role.password"
    done
    "$P/initdb" -D "$STATE/pgdata" -L "$T/usr/share/postgresql/17" --no-locale -E UTF8 \
      --auth-local=reject --auth-host=scram-sha-256 --pwfile="$STATE/admin.password" >/dev/null
    printf '%s\n' "$marker" > "$STATE/marker"
    printf 'local all all reject\nhost mt_genesis_mvp_lab mvp_app 127.0.0.1/32 scram-sha-256\nhost mt_genesis_mvp_lab mvp_auth 127.0.0.1/32 scram-sha-256\nhost all %s 127.0.0.1/32 scram-sha-256\nhost all all 0.0.0.0/0 reject\nhost all all ::0/0 reject\n' "$OS_USER" > "$STATE/pgdata/pg_hba.conf"
    head -c 32 /dev/urandom > "$STATE/rate.key"
    head -c 32 /dev/urandom > "$STATE/cursor.key"
  fi
  ensure_instance_identity
  start_database
  [[ $(admin -d postgres -Atc 'SHOW data_directory') == "$STATE/pgdata" ]] || refuse
  if [[ $(admin -d postgres -Atc "SELECT count(*) FROM pg_database WHERE datname='$DB'") == 0 ]]; then
    MVP_APP_PASSWORD="$(cat "$STATE/mvp_app.password")" MVP_AUTH_PASSWORD="$(cat "$STATE/mvp_auth.password")" admin -d postgres <<'SQL'
\getenv app_password MVP_APP_PASSWORD
\getenv auth_password MVP_AUTH_PASSWORD
CREATE ROLE genesis_app NOLOGIN NOBYPASSRLS;
CREATE ROLE genesis_auth NOLOGIN NOBYPASSRLS;
CREATE ROLE mvp_app LOGIN NOBYPASSRLS IN ROLE genesis_app PASSWORD :'app_password';
CREATE ROLE mvp_auth LOGIN NOBYPASSRLS IN ROLE genesis_auth PASSWORD :'auth_password';
CREATE DATABASE mt_genesis_mvp_lab;
SQL
    admin -d "$DB" <<'SQL'
CREATE TABLE public.mvp_marker(marker text PRIMARY KEY CHECK(marker='MINIMALTYPE_MVP_LAB_ONLY'));
INSERT INTO public.mvp_marker VALUES ('MINIMALTYPE_MVP_LAB_ONLY');
GRANT SELECT ON public.mvp_marker TO genesis_app, genesis_auth;
CREATE TABLE public.mvp_migrations(
  position integer PRIMARY KEY CHECK(position>0),
  filename text UNIQUE NOT NULL, sha256 text NOT NULL,
  status text NOT NULL CHECK(status IN ('pending','applied'))
);
REVOKE ALL ON public.mvp_migrations FROM PUBLIC;
SQL
  fi
  guard_database
  apply_migrations
}
apply_migrations() {
  guard_database
  [[ $(awk '{print $2}' migrations/manifest.sha256) == $(find migrations -maxdepth 1 -name '*.sql' -printf '%f\n' | sort) ]] || refuse
  cmp -s migrations/001_core.review.sql contracts/schema-review/001_core_schema.review.sql || refuse
  (cd migrations && sha256sum --strict -c manifest.sha256)
  local existing position=0 digest filename observed
  existing=$(admin -d "$DB" -Atc 'SELECT position,filename,sha256,status FROM public.mvp_migrations ORDER BY position')
  mapfile -t applied <<< "$existing"
  while read -r digest filename; do
    position=$((position+1))
    [[ "$digest" =~ ^[0-9a-f]{64}$ && "$filename" =~ ^[0-9]{3}_[a-z0-9_.]+\.sql$ &&
       "${filename:0:3}" == "$(printf '%03d' "$position")" ]] || refuse
    observed="${applied[position-1]:-}"
    if [[ -n "$observed" ]]; then
      [[ "$observed" == "$position|$filename|$digest|applied" ]] || refuse
      continue
    fi
    admin -d "$DB" -v pos="$position" -v fn="$filename" -v hash="$digest" <<'SQL'
INSERT INTO public.mvp_migrations(position,filename,sha256,status)
VALUES (:'pos'::integer,:'fn',:'hash','pending');
SQL
    admin -d "$DB" -f "migrations/$filename"
    admin -d "$DB" -v pos="$position" -v fn="$filename" -v hash="$digest" <<'SQL'
UPDATE public.mvp_migrations SET status='applied'
WHERE position=:'pos'::integer AND filename=:'fn' AND sha256=:'hash' AND status='pending';
SQL
  done < migrations/manifest.sha256
  [[ $(admin -d "$DB" -Atc "SELECT count(*) FROM public.mvp_migrations WHERE status='applied'") == "$position" ]] || refuse
  echo "MVP migrations verified: $position"
}
build() {
  guard
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -outputdir "$STATE/build" -Wall -Wcompat -Wincomplete-patterns -Werror -threaded \
    -package aeson -package crypton -package memory -package uuid -package postgresql-simple \
    -package wai -package warp -package http-types -package network -package servant-server -package tagged -package unix \
    -L"$T/usr/lib/x86_64-linux-gnu" dev/MvpMain.hs -o "$STATE/build/minimaltype-mvp-lab"
}
case "${1:-}" in
  init)
    begin_lifecycle
    initialize
    # Successful explicit init preserves the database for operator commands.
    database_owned=false
    ;;
  serve)
    begin_lifecycle
    initialize
    database_owned=true
    build
    "$STATE/build/minimaltype-mvp-lab" "$STATE" "$HTTP_PORT" "$PORT" 9>&- &
    service_pid=$!
    trap 'exit 0' INT TERM
    wait "$service_pid"
    service_pid=
    ;;
  stop-db)
    acquire_lifecycle
    guard
    database_owned=true
    stop_owned_database
    ;;
  instance) instance_identity ;;
  status) guard; "$P/pg_ctl" -D "$STATE/pgdata" status; guard_database ;;
  grant)
    guard_database
    case "${2:-}" in writer@mvp.invalid|second@mvp.invalid) ;; *) echo 'Only explicit synthetic MVP account allowed.' >&2; exit 1 ;; esac
    granted=$(admin -d "$DB" -At -v email="$2" <<'SQL'
WITH added AS (
INSERT INTO genesis.entitlements(owner_id, entitlement, valid_until)
SELECT owner_id, 'cloud_sync', clock_timestamp()+interval '7 days'
FROM genesis.identities WHERE issuer='magic-link-email-v1' AND subject=:'email'
ON CONFLICT(owner_id,entitlement) DO UPDATE SET valid_until=EXCLUDED.valid_until
RETURNING owner_id)
SELECT owner_id FROM added;
SQL
    )
    [[ "$granted" =~ ^[0-9a-f-]{36}$ ]] || { echo 'No verified synthetic account. Redeem login first.' >&2; exit 1; }
    echo 'Explicit synthetic Cloud entitlement granted.'
    ;;
  mail)
    guard
    case "${2:-}" in writer|second) ;; *) echo 'Choose writer or second synthetic mailbox.' >&2; exit 1 ;; esac
    # Operator only. Never log this output or place the raw token in a server URL.
    python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "$STATE/mailbox/$2.json"
    ;;
  *) echo 'Usage: scripts/mvp-lab.sh init | serve | status | stop-db | instance | grant writer@mvp.invalid | mail writer' >&2; exit 2 ;;
esac
