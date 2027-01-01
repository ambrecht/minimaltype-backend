#!/bin/bash
# Disposable GitHub runner only; never execute on a Hetzner/owner environment.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_OS:-} == Linux && $# == 1 ]] || exit 1
release=$(realpath "$1")
(cd "$release" && sha256sum -c SHA256SUMS >/dev/null)
work=$(mktemp -d /tmp/alpha-release-test.XXXXXX)
project="mt-alpha-ci-${work##*.}"
project=${project,,}
compose=(docker compose --env-file "$work/release.env" -p "$project" -f "$release/compose.yaml")
cleanup() {
    "${compose[@]}" down --remove-orphans >/dev/null 2>&1 || true
    # Only the volume of this disposable, randomly named CI project.
    docker volume rm "${project}_pgdata" >/dev/null 2>&1 || true
    sudo rm -rf -- "$work"
}
trap cleanup EXIT
sudo "$release/bin/create-secrets.sh" "$work/secrets"
sudo mkdir -m 700 "$work/backups"
image=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtimeImage"])' "$release/ALPHA01_RELEASE_MANIFEST.json")
postgres_image=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["databaseImage"])' "$release/ALPHA01_RELEASE_MANIFEST.json")
printf 'ALPHA_IMAGE=%s\nALPHA_SECRETS_DIR=%s\nALPHA_BACKUP_DIR=%s\n' "$image" "$work/secrets" "$work/backups" > "$work/release.env"
"${compose[@]}" config --quiet
"${compose[@]}" up -d --wait --wait-timeout 60 db
"${compose[@]}" run --rm --no-deps migrate
"${compose[@]}" run --rm --no-deps migrate
# CI fixture only, generated inside the new isolated DB. No synthetic
# authentication route or fixture is present in any release image or archive.
"${compose[@]}" exec -T db bash -ec 'export PGPASSWORD=$(cat /run/secrets/alpha_admin.password); exec psql -X -h 127.0.0.1 -U alpha_admin -d mt_genesis_alpha -v ON_ERROR_STOP=1' <<'SQL'
BEGIN;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname LIKE 'mt_context_%')
       OR EXISTS(SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid OR r.oid=m.member
            WHERE r.rolname LIKE 'genesis_prod_%')
       OR EXISTS(SELECT 1 FROM pg_roles WHERE rolname LIKE 'genesis_prod_%' AND rolcanlogin)
    THEN RAISE EXCEPTION 'packaged release contains synthetic or enabled production role membership'; END IF;
END $$;
\echo PASS packaged isolated release has no synthetic context roles or production memberships
INSERT INTO genesis.accounts(owner_id,sync_seq) VALUES (gen_random_uuid(),1) RETURNING owner_id \gset
INSERT INTO genesis.alpha_owner(owner_id,bootstrap_hash,bootstrap_expires_at)
VALUES (:'owner_id', sha256(convert_to(gen_random_uuid()::text,'UTF8')), clock_timestamp()+interval '30 minutes');
INSERT INTO genesis.entitlements VALUES (:'owner_id','cloud_sync',clock_timestamp()+interval '1 day');
INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq)
VALUES (:'owner_id',gen_random_uuid(),1,clock_timestamp(),convert_to(E'CI only\nGrüße','UTF8'),13,1);
COMMIT;
SQL
"${compose[@]}" up -d --wait --wait-timeout 90 backend
"${compose[@]}" exec -T backend /usr/local/bin/alpha-healthcheck
status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 -H 'Host: api-alpha.ambrecht.de' http://127.0.0.1:8789/api/ready)
[[ $status == 401 || $status == 403 ]] || { echo 'Unauthenticated readiness unexpectedly available.' >&2; exit 1; }
"${compose[@]}" restart backend
for attempt in $(seq 1 30); do
    if "${compose[@]}" exec -T backend /usr/local/bin/alpha-healthcheck; then break; fi
    sleep 2
done
"${compose[@]}" exec -T backend /usr/local/bin/alpha-healthcheck
"${compose[@]}" run --rm --no-deps backup
backup=$(sudo find "$work/backups" -mindepth 1 -maxdepth 1 -type d -name 'alpha-*' -print)
[[ -n $backup && $(sudo cat "$backup/originals.csv" | wc -l) == 1 ]] || exit 1
expected=$(printf 'CI only\nGrüße' | sha256sum | cut -d' ' -f1)
actual=$(sudo cut -d, -f3 "$backup/originals.csv")
[[ $actual == "$expected" ]] || { echo 'Source hash differs from independent fixture hash.' >&2; exit 1; }
docker run --rm --network none --memory 384m --pids-limit 64 \
    --mount "type=bind,source=$backup,target=/backup,readonly" \
    --mount "type=bind,source=$release/bin,target=/release/bin,readonly" \
    --entrypoint /bin/bash "$postgres_image" /release/bin/restore-check.sh
"${compose[@]}" stop -t 30 backend
"${compose[@]}" stop -t 60 db
printf 'PASS packaged runtime: migration repeat, authenticated readiness, denied anonymous request, restart and original-verified independent restore.\n'
