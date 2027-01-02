#!/bin/bash
source /release/bin/db-client.sh
check_database_marker
[[ -d /backups && $(stat -c %a /backups) == 700 ]] || exit 1
stamp=$(date -u +%Y%m%dT%H%M%SZ)
work=$(mktemp -d /backups/.stage-pending.XXXXXX)
snapshot_pid=
cleanup() {
    if [[ -n $snapshot_pid ]]; then kill "$snapshot_pid" 2>/dev/null || true; wait "$snapshot_pid" || true; fi
    rm -rf -- "$work"
}
trap cleanup EXIT

# Keep the exported snapshot open while both pg_dump and the independent
# original-byte manifest use it. Concurrent writing need not stop.
coproc SNAPSHOT_CONNECTION { exec psql -X -v ON_ERROR_STOP=1 -Atq; }
snapshot_pid=$SNAPSHOT_CONNECTION_PID
printf 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT pg_export_snapshot();\n' >&"${SNAPSHOT_CONNECTION[1]}"
read -r -t 10 snapshot <&"${SNAPSHOT_CONNECTION[0]}"
[[ $snapshot =~ ^[0-9A-Fa-f-]+$ ]] || exit 1
PGOPTIONS='-c statement_timeout=0' timeout 600 pg_dump --snapshot="$snapshot" --format=custom --file="$work/database.dump"
{
    printf "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SET TRANSACTION SNAPSHOT '%s';\n" "$snapshot"
    cat /release/bin/original-manifest.sql
    printf 'COMMIT;\n'
} | psql_stage -q > "$work/originals.csv"
printf 'ROLLBACK;\n\\q\n' >&"${SNAPSHOT_CONNECTION[1]}"
wait "$snapshot_pid"
snapshot_pid=
pg_dumpall --globals-only --no-role-passwords > "$work/roles.sql"
pg_restore --list "$work/database.dump" >/dev/null
(cd "$work" && sha256sum database.dump roles.sql originals.csv > SHA256SUMS && sha256sum -c SHA256SUMS >/dev/null)
final="/backups/${runtime_profile}-${stamp}-${work##*.}"
mv -T -- "$work" "$final"
trap - EXIT
printf 'Verified backup: %s (%s bytes)\n' "${final##*/}" "$(du -sb "$final" | cut -f1)"
