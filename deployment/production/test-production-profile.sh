#!/bin/bash
# CI-only verification of the private production database profile.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_OS:-} == Linux && $# == 1 ]] || exit 1
release=$(realpath "$1")
(cd "$release" && sha256sum --strict -c SHA256SUMS >/dev/null)
work=$(mktemp -d /tmp/mt-prod-profile-ci.XXXXXX)
project="mt-prod-profile-ci-${work##*.}"
project=${project,,}
compose=(docker compose --env-file "$work/release.env" -p "$project" -f "$release/compose.yaml" -f "$release/compose.production.yaml")
cleanup() {
    "${compose[@]}" down --volumes >/dev/null 2>&1 || true
    sudo rm -rf -- "$work"
}
trap cleanup EXIT
sudo "$release/bin/create-secrets.sh" "$work/secrets"
sudo mkdir -m 700 "$work/backups" "$work/invitations"
read -r image pg_image < <(python3 - "$release/PRODUCTION_STAGE_MANIFEST.json" <<'PY'
import json, sys
with open(sys.argv[1]) as manifest:
    release = json.load(manifest)
print(release["runtimeImage"], release["databaseImage"])
PY
)
printf 'PROD_STAGE_IMAGE=%s\nPROD_STAGE_SECRETS_DIR=%s\nPROD_STAGE_BACKUP_DIR=%s\nPROD_STAGE_INVITATION_DIR=%s\n' "$image" "$work/secrets" "$work/backups" "$work/invitations" > "$work/release.env"
"${compose[@]}" config --quiet
"${compose[@]}" up -d --wait --wait-timeout 60 db
[[ $(docker inspect --format '{{range .Mounts}}{{if eq .Destination "/var/lib/postgresql/data"}}{{.Name}}{{end}}{{end}}' "$("${compose[@]}" ps -q db)") == "${project}_production_pgdata" ]]
"${compose[@]}" run --rm --no-deps migrate
"${compose[@]}" run --rm --no-deps migrate
"${compose[@]}" up -d --wait --wait-timeout 90 backend
"${compose[@]}" exec -T backend /usr/local/bin/production-stage-healthcheck
[[ -z $(docker port "$("${compose[@]}" ps -q db)") ]]
[[ -z $(docker port "$("${compose[@]}" ps -q backend)") ]]
if "${compose[@]}" run --rm --no-deps provision fixture.json; then
    echo 'Production accepted synthetic stage provisioning.' >&2
    exit 1
fi
admin_sql() {
    "${compose[@]}" exec -T db bash -ec 'export PGPASSWORD=$(cat /run/secrets/prod_stage_admin.password); exec psql -X -h 127.0.0.1 -U prod_stage_admin -d mt_genesis_production -v ON_ERROR_STOP=1 -Atq'
}
admin_sql <<'SQL' | grep -Fxq 'mt_genesis_production|MINIMALTYPE_PRODUCTION|25'
SELECT current_database(), marker, (SELECT count(*) FROM public.stage_migrations WHERE status = 'applied')
FROM public.prod_stage_marker;
SQL
if "${compose[@]}" run --rm --no-deps -e MT_PROD_DB_PROFILE=stage backup; then
    echo 'Stage backup accepted the production database.' >&2
    exit 1
fi
admin_sql <<'SQL'
BEGIN;
INSERT INTO genesis.accounts(owner_id,sync_seq) VALUES(gen_random_uuid(),1) RETURNING owner_id \gset
INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq)
VALUES(:'owner_id',gen_random_uuid(),1,clock_timestamp(),convert_to(E'CI only\nGrüße','UTF8'),13,1);
COMMIT;
SQL
"${compose[@]}" run --rm --no-deps backup
backup=$(sudo find "$work/backups" -mindepth 1 -maxdepth 1 -type d -name 'production-*' -print)
[[ -n $backup ]]
sudo test -d "$backup"
sudo env MT_PROD_DB_PROFILE=production "$release/bin/backup-status.sh" "$work/backups"
if sudo "$release/bin/backup-status.sh" "$work/backups"; then
    echo 'Stage backup status accepted the production backup directory.' >&2
    exit 1
fi
expected=$(printf 'CI only\nGrüße' | sha256sum | cut -d' ' -f1)
[[ $(sudo cut -d, -f3 "$backup/originals.csv") == "$expected" ]]
restore=(docker run --rm --network none --memory 384m --pids-limit 64
    --mount "type=bind,source=$backup,target=/backup,readonly"
    --mount "type=bind,source=$release/bin,target=/release/bin,readonly"
    --entrypoint /bin/bash)
"${restore[@]}" -e MT_PROD_DB_PROFILE=production "$pg_image" /release/bin/restore-check.sh
if "${restore[@]}" "$pg_image" /release/bin/restore-check.sh; then
    echo 'Stage restore accepted the production marker.' >&2
    exit 1
fi
"${compose[@]}" stop backend
admin_sql <<'SQL'
ALTER TABLE public.prod_stage_marker DROP CONSTRAINT prod_stage_marker_marker_check;
UPDATE public.prod_stage_marker SET marker = 'MINIMALTYPE_PRODUCTION_STAGE_ONLY';
SQL
set +e
rejected=$(timeout 30 "${compose[@]}" run --rm --no-deps backend 2>&1)
status=$?
set -e
if [[ $status != 1 || $rejected != *'production candidate stopped or unavailable'* ]]; then
    echo 'Production runtime did not refuse the Stage marker as expected.' >&2
    exit 1
fi
echo 'PASS isolated production database, restricted runtime, synthetic provisioning denied, distinct backup and restore marker.'
