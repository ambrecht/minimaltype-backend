#!/bin/bash
# Disposable hosted CI, not a deployment command.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_OS:-} == Linux && $# == 1 ]] || exit 1
release=$(realpath "$1")
(cd "$release" && sha256sum --strict -c SHA256SUMS >/dev/null)
work=$(mktemp -d /tmp/production-stage-test.XXXXXX)
project="mt-prod-stage-ci-${work##*.}"
project=${project,,}
compose=(docker compose --env-file "$work/release.env" -p "$project" -f "$release/compose.yaml")
cleanup() {
    "${compose[@]}" down --remove-orphans >/dev/null 2>&1 || true
    docker volume rm "${project}_pgdata" >/dev/null 2>&1 || true
    sudo rm -rf -- "$work"
}
trap cleanup EXIT
sudo "$release/bin/create-secrets.sh" "$work/secrets"
sudo mkdir -m 700 "$work/backups"
image=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtimeImage"])' "$release/PRODUCTION_STAGE_MANIFEST.json")
pg_image=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["databaseImage"])' "$release/PRODUCTION_STAGE_MANIFEST.json")
image_id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtimeImageId"])' "$release/PRODUCTION_STAGE_MANIFEST.json")
[[ $(docker image inspect --format '{{.Id}}' "$image") == "$image_id" ]]
printf 'PROD_STAGE_IMAGE=%s\nPROD_STAGE_SECRETS_DIR=%s\nPROD_STAGE_BACKUP_DIR=%s\n' "$image" "$work/secrets" "$work/backups" > "$work/release.env"
"${compose[@]}" config --quiet
"${compose[@]}" up -d --wait --wait-timeout 60 db
"${compose[@]}" run --rm --no-deps migrate
"${compose[@]}" run --rm --no-deps migrate
"${compose[@]}" up -d --wait --wait-timeout 90 backend
"${compose[@]}" exec -T backend /usr/local/bin/production-stage-healthcheck
backend_id=$("${compose[@]}" ps -q backend)
db_id=$("${compose[@]}" ps -q db)
[[ -z $(docker port "$backend_id") && -z $(docker port "$db_id") ]]
# Direct loopback check inside backend's namespace, no proxy/peer bypass.
"${compose[@]}" exec -T backend bash -se <<'BASH'
status=$(curl --noproxy '*' -s --max-time 5 -o /dev/null -w '%{http_code}' -H 'Host: minimaltype-prod-archive.invalid' http://127.0.0.1:8791/internal/v1/prod-archive/ready)
[[ $status == 403 ]] || exit 1
status=$(curl --noproxy '*' -s --max-time 5 -o /dev/null -w '%{http_code}' -H 'Host: minimaltype-prod-entry.invalid' -X POST -H 'Content-Type: application/json' --data '{}' http://127.0.0.1:8790/internal/v1/prod-entry/auth/challenge)
[[ $status == 403 ]] || exit 1
key=$(cat /run/secrets/prod_entry.key)
status=$({ printf 'header = "Host: minimaltype-prod-entry.invalid"\n'; printf 'header = "X-MinimalType-Production-Entry-Key-Id: %s"\n' "$MT_PROD_STAGE_ENTRY_KEY_ID"; printf 'header = "X-MinimalType-Production-Entry-Key: %s"\n' "$key"; } | curl --config - --noproxy '*' -s --max-time 5 -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data '{}' http://127.0.0.1:8790/internal/v1/prod-entry/auth/challenge)
[[ $status == 400 ]] || exit 1
BASH
# Runtime restart must recover independent readiness, no data changed.
"${compose[@]}" restart backend
for attempt in $(seq 1 30); do
    if "${compose[@]}" exec -T backend /usr/local/bin/production-stage-healthcheck; then break; fi
    sleep 2
done
"${compose[@]}" exec -T backend /usr/local/bin/production-stage-healthcheck
# Seed only this disposable stage's synthetic original, independent of the
# later verified real BFF ceremony integration. No synthetic fixtures in image.
"${compose[@]}" exec -T db bash -ec 'export PGPASSWORD=$(cat /run/secrets/prod_stage_admin.password); exec psql -X -h 127.0.0.1 -U prod_stage_admin -d mt_genesis_production_stage -v ON_ERROR_STOP=1' <<'SQL'
BEGIN;
DO $$ BEGIN
 IF (SELECT marker FROM public.prod_stage_marker) <> 'MINIMALTYPE_PRODUCTION_STAGE_ONLY'
    OR EXISTS (SELECT 1 FROM genesis.accounts) THEN RAISE EXCEPTION 'not fresh disposable stage'; END IF;
END $$;
INSERT INTO genesis.accounts(owner_id,sync_seq) VALUES(gen_random_uuid(),1) RETURNING owner_id \gset
INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq)
VALUES(:'owner_id',gen_random_uuid(),1,clock_timestamp(),convert_to(E'CI only\nGrüße','UTF8'),13,1);
COMMIT;
SQL
"${compose[@]}" run --rm --no-deps backup
backup=$(sudo find "$work/backups" -mindepth 1 -maxdepth 1 -type d -name 'stage-*' -print)
[[ -n $backup && $(sudo cat "$backup/originals.csv" | wc -l) == 1 ]]
expected=$(printf 'CI only\nGrüße' | sha256sum | cut -d' ' -f1)
actual=$(sudo cut -d, -f3 "$backup/originals.csv")
[[ $actual == "$expected" ]]
docker run --rm --network none --memory 384m --pids-limit 64 \
    --mount "type=bind,source=$backup,target=/backup,readonly" \
    --mount "type=bind,source=$release/bin,target=/release/bin,readonly" \
    --entrypoint /bin/bash "$pg_image" /release/bin/restore-check.sh
"${compose[@]}" stop -t 30 backend
"${compose[@]}" stop -t 60 db
printf 'PASS packaged stage: exact runtime image, restricted SCRAM roles, migration repeat, key-only readiness, entry/anonymous denial, restart, no published ports, original-verified independent restore.\n'
