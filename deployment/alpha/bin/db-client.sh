# Sourced by one-shot database administration jobs, not by the API runtime.
# Deployment refuses all other targets, including the historic MVP and PG16.
set -euo pipefail
umask 077
[[ ${PGHOST:-} == db && ${PGPORT:-} == 5432 && ${PGDATABASE:-} == mt_genesis_alpha &&
   ${PGUSER:-} == alpha_admin ]] || { echo 'Unexpected database target.' >&2; exit 1; }
read_secret() {
    local value
    value=$(cat "/run/secrets/$1")
    [[ $value =~ ^[0-9a-f]{64}$ ]] || { echo 'Invalid secret file.' >&2; exit 1; }
    printf '%s' "$value"
}
export PGPASSWORD
PGPASSWORD=$(read_secret alpha_admin.password)
export PGCONNECT_TIMEOUT=5
psql_alpha() { psql -X -v ON_ERROR_STOP=1 "$@"; }
check_database_target() {
    local target
    target=$(psql_alpha -Atc "SELECT current_database() || '|' || current_user || '|' || current_setting('server_version_num')")
    [[ $target == 'mt_genesis_alpha|alpha_admin|170012' ]] || {
        echo 'Unexpected PostgreSQL version or database identity.' >&2; exit 1;
    }
}
check_alpha_marker() {
    check_database_target
    [[ $(psql_alpha -Atc 'SELECT marker FROM public.alpha_deployment_marker') == 'MINIMALTYPE_ALPHA_01_DEDICATED' ]] || {
        echo 'Dedicated Alpha deployment marker missing.' >&2; exit 1;
    }
}
