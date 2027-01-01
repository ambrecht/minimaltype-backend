#!/bin/bash
# Disposable native adapter test. The actual container package still requires CI.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../../.."
root=$PWD
T=/tmp/mt-toolchain
P=$T/usr/lib/postgresql/17/bin
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
export PATH="$P:$PATH"
work=$(mktemp -d /tmp/mt-prod-stage-native.XXXXXX)
source scripts/restore-lab-listener.sh
cleanup() {
    for sub in source target; do
        if [[ -d "$work/$sub/cluster" ]]; then "$P/pg_ctl" -D "$work/$sub/cluster" -m immediate -w stop >/dev/null 2>&1 || true; fi
    done
    rm -rf "$work"
}
trap cleanup EXIT
mkdir -m 700 "$work"/{source,target,secrets,release,backups}
cp -r deployment/production/bin migrations "$work/release/"
for name in prod_stage_admin.password prod_app.password prod_bearer.password prod_entry.password; do
    od -An -v -tx1 -N32 /dev/urandom | tr -d ' \n' > "$work/secrets/$name"
    printf '\n' >> "$work/secrets/$name"
done
export PGPASSWORD=$(cat "$work/secrets/prod_stage_admin.password")
for sub in source target; do
    "$P/initdb" -D "$work/$sub/cluster" -L "$T/usr/share/postgresql/17" --no-locale -E UTF8 --username=prod_stage_admin --pwfile="$work/secrets/prod_stage_admin.password" --auth-local=trust --auth-host=scram-sha-256 >/dev/null
    printf '%s\n' 'host all all 127.0.0.1/32 scram-sha-256' 'host all all 0.0.0.0/0 reject' 'host all all ::0/0 reject' > "$work/$sub/cluster/pg_hba.conf"
done
source_port=$(start_synthetic_restore_listener "$P" "$work/source/cluster" "$work/source" prod_stage_admin)
target_port=$(start_synthetic_restore_listener "$P" "$work/target/cluster" "$work/target" prod_stage_admin)
# Only substitute the native test's guarded endpoint/mount paths; production
# candidate scripts retain the literal db/5432 and /release and /run/secrets.
for script in db-client.sh migrate.sh backup.sh; do
    sed -i -e "s|/release/|$work/release/|g" -e "s|/run/secrets/|$work/secrets/|g" -e "s|/backups|$work/backups|g" "$work/release/bin/$script"
done
sed -i -e 's/== db /== 127.0.0.1 /' -e "s/== 5432 /== $source_port /" "$work/release/bin/db-client.sh"
export PGHOST=127.0.0.1 PGPORT=$source_port PGUSER=prod_stage_admin PGDATABASE=mt_genesis_production_stage
createdb "$PGDATABASE"
bash "$work/release/bin/migrate.sh"
bash "$work/release/bin/migrate.sh"
# Prove retained migration prefix is not silently repaired or replayed.
psql -X -v ON_ERROR_STOP=1 -c "UPDATE public.stage_migrations SET status='pending' WHERE position=20" >/dev/null
if bash "$work/release/bin/migrate.sh"; then echo 'Pending ledger was accepted' >&2; exit 1; fi
[[ $(psql -XAt -c 'SELECT status FROM public.stage_migrations WHERE position=20') == pending ]]
# Reset only the synthetic mutation to exercise later checks, never live state.
psql -X -v ON_ERROR_STOP=1 -c "UPDATE public.stage_migrations SET status='applied' WHERE position=20" >/dev/null
psql -X -v ON_ERROR_STOP=1 -c "GRANT genesis_auth TO prod_stage_bearer" >/dev/null
if bash "$work/release/bin/migrate.sh"; then echo 'Unexpected authority accepted' >&2; exit 1; fi
psql -X -v ON_ERROR_STOP=1 -c "REVOKE genesis_auth FROM prod_stage_bearer" >/dev/null
bash "$work/release/bin/migrate.sh"
psql -X -v ON_ERROR_STOP=1 <<'SQL' >/dev/null
INSERT INTO genesis.accounts(owner_id,sync_seq) VALUES(gen_random_uuid(),1) RETURNING owner_id \gset
INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq)
VALUES(:'owner_id',gen_random_uuid(),1,clock_timestamp(),convert_to(E'CI only\nGrüße','UTF8'),13,1);
SQL
bash "$work/release/bin/backup.sh"
backup=$(find "$work/backups" -mindepth 1 -maxdepth 1 -type d -name 'stage-*' -print)
[[ $(wc -l < "$backup/originals.csv") == 1 ]]
expected=$(printf 'CI only\nGrüße' | sha256sum | cut -d' ' -f1)
[[ $(cut -d, -f3 "$backup/originals.csv") == "$expected" ]]
# Same role-and-original restore verification against another fresh DB.
export PGPORT=$target_port PGDATABASE=postgres
[[ $(grep -cx 'CREATE ROLE prod_stage_admin;' "$backup/roles.sql") == 1 ]]
grep -vx 'CREATE ROLE prod_stage_admin;' "$backup/roles.sql" | psql -X -q -v ON_ERROR_STOP=1 >/dev/null
createdb -O prod_stage_admin mt_genesis_production_stage
psql -X -v ON_ERROR_STOP=1 -c 'REVOKE CONNECT,TEMPORARY ON DATABASE mt_genesis_production_stage FROM PUBLIC; GRANT CONNECT ON DATABASE mt_genesis_production_stage TO prod_stage_app,prod_stage_bearer,prod_stage_entry' >/dev/null
export PGDATABASE=mt_genesis_production_stage
pg_restore --exit-on-error --dbname="$PGDATABASE" "$backup/database.dump" >/dev/null
psql -X -q -v ON_ERROR_STOP=1 -f deployment/production/bin/original-manifest.sql > "$work/restored.csv"
cmp -s "$backup/originals.csv" "$work/restored.csv"
psql -X -q -v ON_ERROR_STOP=1 -f deployment/production/bin/verify-roles.sql >/dev/null
[[ $(psql -XAt -c "SELECT count(*) FROM public.stage_migrations WHERE status='applied'") == 20 ]]
echo 'PASS actual native PG17.12 SCRAM roles, 20 repeat-safe migration entries, pending/drift refusal, isolated exact-original and role restore.'
