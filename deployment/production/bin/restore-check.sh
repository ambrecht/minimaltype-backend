#!/bin/bash
# Intended ONLY for a one-off PostgreSQL 17 image with --network none, no
# existing data volume, and a read-only mount of the selected backup.
set -euo pipefail
umask 077
source /release/bin/database-profile.sh
[[ $# == 0 && $(id -u) == 0 && -d /backup && $(postgres --version) =~ ^postgres[[:space:]]\(PostgreSQL\)[[:space:]]17\.12([[:space:]]|$) ]] || exit 1
[[ $(cat /proc/net/route | wc -l) == 1 ]] || { echo 'Restore container must have no network route.' >&2; exit 1; }
(cd /backup && sha256sum -c SHA256SUMS >/dev/null)
# Restore files remain private: use a local isolated socket and an entirely
# fresh database directory; the source cluster is never connected.
work=$(mktemp -d /tmp/stage-restore.XXXXXX)
chown postgres:postgres "$work"
cleanup() {
    gosu postgres pg_ctl -D "$work/pgdata" -m fast -w stop >/dev/null 2>&1 || true
    rm -rf -- "$work"
}
trap cleanup EXIT
mkdir -m 700 "$work/socket"
chown postgres:postgres "$work/socket"
gosu postgres initdb -D "$work/pgdata" -U prod_stage_admin --auth-local=trust --auth-host=reject --encoding=UTF8 --no-locale >/dev/null
gosu postgres pg_ctl -D "$work/pgdata" -o "-h '' -k $work/socket" -l "$work/server.log" -w start >/dev/null
export PGHOST="$work/socket" PGPORT=5432 PGUSER=prod_stage_admin PGDATABASE=postgres
unset PGPASSWORD PGOPTIONS PGSERVICE PGSERVICEFILE PGHOSTADDR
# Membership grants in PostgreSQL 17 preserve GRANTED BY prod_stage_admin.
# Restore as the same bootstrap superuser; omit only its already-existing
# CREATE ROLE statement. All ALTER ROLE and GRANTED BY statements remain.
[[ $(grep -cx 'CREATE ROLE prod_stage_admin;' /backup/roles.sql) == 1 ]] || exit 1
grep -vx 'CREATE ROLE prod_stage_admin;' /backup/roles.sql |
    psql -X -q -v ON_ERROR_STOP=1 >/dev/null
createdb -O prod_stage_admin "$runtime_database"
psql -X -q -v ON_ERROR_STOP=1 --set="runtime_database=$runtime_database" <<'SQL'
REVOKE CONNECT,TEMPORARY ON DATABASE :"runtime_database" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"runtime_database" TO prod_stage_app,prod_stage_bearer,prod_stage_entry;
SQL
export PGDATABASE="$runtime_database"
pg_restore --exit-on-error --dbname="$PGDATABASE" /backup/database.dump >/dev/null
psql -X -q -v ON_ERROR_STOP=1 -f /release/bin/original-manifest.sql > "$work/originals.csv"
cmp -s /backup/originals.csv "$work/originals.csv" || { echo 'Original hash manifest differs after restore.' >&2; exit 1; }
result=$(psql -X -qAt -v ON_ERROR_STOP=1 --set="runtime_marker=$runtime_marker" <<'SQL'
SELECT (SELECT marker FROM public.prod_stage_marker) = :'runtime_marker'
    AND NOT EXISTS (SELECT 1 FROM public.stage_migrations WHERE status <> 'applied')
    AND NOT EXISTS (SELECT 1 FROM genesis.originals WHERE original_sha256 <> sha256(original_utf8))
;
SQL
)
psql -X -q -v ON_ERROR_STOP=1 -f /release/bin/verify-roles.sql >/dev/null
[[ $result == t ]] || { echo 'Restored schema or role checks failed.' >&2; exit 1; }
printf 'Independent restore verified all %s original hashes and core role separation.\n' "$(wc -l < "$work/originals.csv")"
