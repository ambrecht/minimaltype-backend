#!/bin/bash
# Explicit operator-only *stage* invitation. No existing owner lookup, public
# registration, recovery bypass, migration or real production account.
set +x
set -euo pipefail
umask 077
[[ ${MT_PROD_STAGE_PROVISION_ENABLE:-} == 1 && $# -ge 1 && $# -le 2 && $1 =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}\.json$ ]] || {
    echo 'Explicit stage-only invitation approval and new filename required.' >&2; exit 1;
}
filename=$1
cloud=false
if [[ $# == 2 ]]; then
    [[ $2 == --synthetic-cloud-day ]] || exit 1
    cloud=true
fi
source /release/bin/db-client.sh
check_stage_marker
dir=/invitations
[[ -d "$dir" && ! -L "$dir" && -O "$dir" && $(stat -c '%a' "$dir") == 700 ]] || {
    echo 'Private stage invitation directory 0700 required.' >&2; exit 1;
}
output="$dir/$filename"
[[ ! -e "$output" && ! -L "$output" ]] || { echo 'Invitation filename already exists.' >&2; exit 1; }
lock="$output.lock"
mkdir -m 700 -- "$lock" || { echo 'Invitation creation already running or interrupted.' >&2; exit 1; }
temporary=$(mktemp "$dir/.invitation.XXXXXX")
trap 'rm -f -- "$temporary"; rmdir -- "$lock"' EXIT
[[ ! -e "$output" && ! -L "$output" ]] || exit 1
handle=$(od -An -v -tx1 -N32 /dev/urandom | tr -d ' \n')
grant=$(head -c 48 /dev/urandom | base64 -w0 | tr '+/' '-_')
digest=$(printf '%s' "$grant" | sha256sum | cut -d' ' -f1)
[[ $handle =~ ^[0-9a-f]{64}$ && $grant =~ ^[A-Za-z0-9_-]{64}$ && $digest =~ ^[0-9a-f]{64}$ ]] || exit 1
# Only hash/handle generated here enter SQL. Exact stage identity checked
# again within the transaction. Existing accounts can never be overwritten.
result=$(psql_stage -Atq 2>/dev/null <<SQL
BEGIN;
DO \$\$ BEGIN
IF current_database()<>'mt_genesis_production_stage' OR current_user<>'prod_stage_admin'
 OR (SELECT array_agg(marker) FROM public.prod_stage_marker) IS DISTINCT FROM ARRAY['MINIMALTYPE_PRODUCTION_STAGE_ONLY']::text[]
 THEN RAISE EXCEPTION 'wrong stage authority'; END IF;
END \$\$;
WITH account AS (
 INSERT INTO genesis.accounts(owner_id) VALUES(gen_random_uuid()) RETURNING owner_id
), handle AS (
 INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
 SELECT owner_id,decode('$handle','hex') FROM account RETURNING owner_id
), invitation AS (
 INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
 SELECT owner_id,decode('$digest','hex'),statement_timestamp(),statement_timestamp()+interval '15 minutes'
 FROM handle RETURNING owner_id,expires_at
), optional_entitlement AS (
 INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until)
 SELECT owner_id,'cloud_sync',statement_timestamp()+interval '1 day' FROM invitation WHERE $cloud
 RETURNING owner_id
)
SELECT owner_id::text||'|'||to_char(expires_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') FROM invitation;
COMMIT;
SQL
) || { echo 'Stage invitation transaction failed; no automatic retry.' >&2; exit 1; }
IFS='|' read -r owner expiry <<< "$result"
[[ $owner =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ && $expiry =~ ^[0-9TZ:.-]+$ ]] || exit 1
[[ $(psql_stage -Atq 2>/dev/null -c "SELECT count(*) FROM genesis.prod_onboarding_grants WHERE owner_id='$owner' AND grant_hash=decode('$digest','hex') AND consumed_at IS NULL AND expires_at>clock_timestamp()") == 1 ]] || exit 1
# Only private artifact contains raw one-use secret; no stdout/SQL/log/argv.
printf '{"ownerId":"%s","onboardingGrant":"%s","expiresAt":"%s"}\n' "$owner" "$grant" "$expiry" > "$temporary"
chmod 600 "$temporary"
ln -- "$temporary" "$output"
printf 'Created a private one-use synthetic stage invitation; expiry 15 minutes.\n'
