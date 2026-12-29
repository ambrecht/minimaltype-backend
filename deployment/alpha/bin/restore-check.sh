#!/bin/bash
# Intended ONLY for a one-off PostgreSQL 17 image with --network none, no
# existing data volume, and a read-only mount of the selected backup.
set -euo pipefail
umask 077
[[ $# == 0 && $(id -u) == 0 && -d /backup && $(postgres --version) =~ ^postgres[[:space:]]\(PostgreSQL\)[[:space:]]17\.12([[:space:]]|$) ]] || exit 1
[[ $(cat /proc/net/route | wc -l) == 1 ]] || { echo 'Restore container must have no network route.' >&2; exit 1; }
(cd /backup && sha256sum -c SHA256SUMS >/dev/null)
# Restore files remain private: use a local isolated socket and an entirely
# fresh database directory; the source cluster is never connected.
work=$(mktemp -d /tmp/alpha-restore.XXXXXX)
chown postgres:postgres "$work"
cleanup() {
    gosu postgres pg_ctl -D "$work/pgdata" -m fast -w stop >/dev/null 2>&1 || true
    rm -rf -- "$work"
}
trap cleanup EXIT
mkdir -m 700 "$work/socket"
chown postgres:postgres "$work/socket"
gosu postgres initdb -D "$work/pgdata" -U alpha_admin --auth-local=trust --auth-host=reject --encoding=UTF8 --no-locale >/dev/null
gosu postgres pg_ctl -D "$work/pgdata" -o "-h '' -k $work/socket" -l "$work/server.log" -w start >/dev/null
export PGHOST="$work/socket" PGPORT=5432 PGUSER=alpha_admin PGDATABASE=postgres
unset PGPASSWORD PGOPTIONS PGSERVICE PGSERVICEFILE PGHOSTADDR
# Membership grants in PostgreSQL 17 preserve GRANTED BY alpha_admin.
# Restore as the same bootstrap superuser; omit only its already-existing
# CREATE ROLE statement. All ALTER ROLE and GRANTED BY statements remain.
[[ $(grep -cx 'CREATE ROLE alpha_admin;' /backup/roles.sql) == 1 ]] || exit 1
grep -vx 'CREATE ROLE alpha_admin;' /backup/roles.sql |
    psql -X -q -v ON_ERROR_STOP=1 >/dev/null
createdb -O alpha_admin mt_genesis_alpha
psql -X -q -v ON_ERROR_STOP=1 -c '
    REVOKE CONNECT,TEMPORARY ON DATABASE mt_genesis_alpha FROM PUBLIC;
    GRANT CONNECT ON DATABASE mt_genesis_alpha TO alpha_app,alpha_auth;'
export PGDATABASE=mt_genesis_alpha
pg_restore --exit-on-error --dbname="$PGDATABASE" /backup/database.dump >/dev/null
psql -X -q -v ON_ERROR_STOP=1 -f /release/bin/original-manifest.sql > "$work/originals.csv"
cmp -s /backup/originals.csv "$work/originals.csv" || { echo 'Original hash manifest differs after restore.' >&2; exit 1; }
result=$(psql -X -qAt -v ON_ERROR_STOP=1 <<'SQL'
SELECT (SELECT marker FROM public.alpha_deployment_marker) = 'MINIMALTYPE_ALPHA_01_DEDICATED'
    AND NOT EXISTS (SELECT 1 FROM public.alpha_migrations WHERE status <> 'applied')
    AND NOT EXISTS (SELECT 1 FROM genesis.originals WHERE original_sha256 <> sha256(original_utf8))
    AND pg_has_role('alpha_app','genesis_app','MEMBER')
    AND pg_has_role('alpha_auth','genesis_alpha_auth','MEMBER')
    AND NOT pg_has_role('alpha_auth','genesis_auth','MEMBER');
SQL
)
[[ $result == t ]] || { echo 'Restored schema or role checks failed.' >&2; exit 1; }
printf 'Independent restore verified all %s original hashes and core role separation.\n' "$(wc -l < "$work/originals.csv")"
