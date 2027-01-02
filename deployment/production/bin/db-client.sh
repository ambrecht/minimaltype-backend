# Sourced by isolated database administration jobs. No host configuration.
set -euo pipefail
umask 077
source /release/bin/database-profile.sh
[[ ${PGHOST:-} == db && ${PGPORT:-} == 5432 && ${PGDATABASE:-} == "$runtime_database" && ${PGUSER:-} == prod_stage_admin ]] || { echo 'Wrong database target.' >&2; exit 1; }
read_secret() {
    local value
    value=$(cat "/run/secrets/$1")
    [[ $value =~ ^[0-9a-f]{64}$ ]] || { echo 'Invalid secret file.' >&2; exit 1; }
    printf '%s' "$value"
}
export PGCONNECT_TIMEOUT=5 PGPASSWORD
PGPASSWORD=$(read_secret prod_stage_admin.password)
psql_stage() { psql -X -v ON_ERROR_STOP=1 "$@"; }
check_database_target() {
    local target
    target=$(psql_stage -Atc "SELECT current_database() || '|' || current_user || '|' || current_setting('server_version_num')")
    [[ $target == "$runtime_database|prod_stage_admin|170012" ]] || { echo 'Wrong database identity/version.' >&2; exit 1; }
}
check_database_marker() {
    check_database_target
    [[ $(psql_stage -Atc 'SELECT marker FROM public.prod_stage_marker') == "$runtime_marker" ]] || { echo 'Missing dedicated database marker.' >&2; exit 1; }
}

check_stage_marker() {
    [[ $runtime_profile == stage ]] || { echo 'Stage authority required.' >&2; exit 1; }
    check_database_marker
}
