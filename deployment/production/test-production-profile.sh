#!/bin/bash
# CI-only verification of the private production database profile.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_OS:-} == Linux && ( $# == 1 || ( $# == 2 && $2 == --owner-pilot ) ) ]] || exit 1
pilot=false
[[ $# == 1 ]] || pilot=true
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
sudo mkdir -m 700 "$work/backups" "$work/invitations" "$work/owner-invitations"
read -r image pg_image < <(python3 - "$release/PRODUCTION_STAGE_MANIFEST.json" <<'PY'
import json, sys
with open(sys.argv[1]) as manifest:
    release = json.load(manifest)
print(release["runtimeImage"], release["databaseImage"])
PY
)
printf 'PROD_STAGE_IMAGE=%s\nPROD_STAGE_SECRETS_DIR=%s\nPROD_STAGE_BACKUP_DIR=%s\nPROD_STAGE_INVITATION_DIR=%s\nPROD_OWNER_INVITATION_DIR=%s\n' "$image" "$work/secrets" "$work/backups" "$work/invitations" "$work/owner-invitations" > "$work/release.env"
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
# Confirm production invitation is opt-in and cannot be invoked through Stage.
owner_tool=("${compose[@]}" --profile production-owner-tools run --rm --no-deps)
if "${owner_tool[@]}" provision-first-owner refused.json --confirmed-first-account; then
    echo 'First-owner provisioning accepted without enable flag.' >&2; exit 1
fi
if "${owner_tool[@]}" -e MT_PROD_FIRST_OWNER_ENABLE=1 -e MT_PROD_DB_PROFILE=stage provision-first-owner refused.json --confirmed-first-account; then
    echo 'First-owner provisioning accepted Stage profile.' >&2; exit 1
fi
if "${owner_tool[@]}" -e MT_PROD_FIRST_OWNER_ENABLE=1 -e MT_PROD_STAGE_PROVISION_ENABLE=1 provision-first-owner refused.json --confirmed-first-account; then
    echo 'First-owner provisioning accepted mixed Stage flag.' >&2; exit 1
fi
if "${owner_tool[@]}" -e MT_PROD_FIRST_OWNER_ENABLE=1 provision-first-owner refused.json --synthetic-cloud-day; then
    echo 'First-owner provisioning accepted synthetic entitlement.' >&2; exit 1
fi
[[ $(admin_sql <<'SQL'
SELECT count(*) FROM genesis.accounts;
SQL
) == 0 ]]
sudo test ! -e "$work/owner-invitations/refused.json"
args=(first-owner.json --confirmed-first-account)
if [[ $pilot == true ]]; then args+=(--cloud-acceptance-day); fi
"${owner_tool[@]}" -e MT_PROD_FIRST_OWNER_ENABLE=1 provision-first-owner "${args[@]}"
# The private file is never printed. Independently validate byte-format, mode,
# token hash, database linkage, expiry and explicitly scoped entitlement.
read -r first_owner grant_hash < <(sudo python3 - "$work/owner-invitations/first-owner.json" <<'PY'
import datetime, hashlib, json, os, re, stat, sys, uuid
p=sys.argv[1]
st=os.lstat(p)
assert stat.S_ISREG(st.st_mode) and stat.S_IMODE(st.st_mode)==0o600 and st.st_uid==0
with open(p) as f: value=json.load(f)
assert set(value)=={'ownerId','onboardingGrant','expiresAt'}
assert str(uuid.UUID(value['ownerId']))==value['ownerId']
assert re.fullmatch(r'[A-Za-z0-9_-]{64}',value['onboardingGrant'])
expiry=datetime.datetime.fromisoformat(value['expiresAt'].replace('Z','+00:00'))
assert 0<(expiry-datetime.datetime.now(datetime.timezone.utc)).total_seconds()<=901
print(value['ownerId'],hashlib.sha256(value['onboardingGrant'].encode()).hexdigest())
PY
)
[[ $first_owner =~ ^[0-9a-f-]{36}$ && $grant_hash =~ ^[0-9a-f]{64}$ ]]
expected_entitlements=0
[[ $pilot == false ]] || expected_entitlements=1
admin_sql <<SQL | grep -Fxq "1|1|1|$expected_entitlements|$expected_entitlements|0"
SELECT (SELECT count(*) FROM genesis.accounts),
 (SELECT count(*) FROM genesis.prod_user_handles WHERE owner_id='$first_owner'),
 (SELECT count(*) FROM genesis.prod_onboarding_grants WHERE owner_id='$first_owner' AND grant_hash=decode('$grant_hash','hex') AND consumed_at IS NULL AND expires_at>clock_timestamp() AND expires_at-issued_at=interval '15 minutes'),
 (SELECT count(*) FROM genesis.entitlements),
 (SELECT count(*) FROM genesis.entitlements WHERE owner_id='$first_owner' AND entitlement='cloud_sync' AND valid_until>clock_timestamp() AND valid_until<=clock_timestamp()+interval '1 day'),
 (SELECT count(*) FROM genesis.entitlements WHERE entitlement='live_publish');
SQL
before=$(sudo sha256sum "$work/owner-invitations/first-owner.json")
if "${owner_tool[@]}" -e MT_PROD_FIRST_OWNER_ENABLE=1 provision-first-owner "${args[@]}"; then
    echo 'First-owner existing filename accepted.' >&2; exit 1
fi
if "${owner_tool[@]}" -e MT_PROD_FIRST_OWNER_ENABLE=1 provision-first-owner second-owner.json --confirmed-first-account --cloud-acceptance-day; then
    echo 'First-owner provisioning accepted nonempty database.' >&2; exit 1
fi
[[ $(sudo sha256sum "$work/owner-invitations/first-owner.json") == "$before" ]]
sudo test ! -e "$work/owner-invitations/second-owner.json"
[[ $(admin_sql <<'SQL'
SELECT count(*) FROM genesis.accounts;
SQL
) == 1 ]]
echo 'PASS explicit initial-owner invitation; private file/hash/expiry, no implicit LIVE, no overwrite or second account.'
if [[ $pilot == true ]]; then
    echo 'PASS explicit one-day cloud acceptance entitlement only.'
    exit 0
fi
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
