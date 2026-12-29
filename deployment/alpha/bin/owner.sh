#!/bin/bash
# Offline owner provisioning or explicit recovery. Tokens are supplied without
# echo, never in arguments/output, and persisted only as SHA-256 digests.
source /release/bin/db-client.sh
check_alpha_marker
case ${1:-create} in
    id)
        owner=$(psql_alpha -Atc 'SELECT genesis.alpha_owner_id()')
        [[ $owner =~ ^[0-9a-f-]{36}$ ]] || exit 1
        printf '%s\n' "$owner"
        exit 0
        ;;
    create|recover) ;;
    *) echo 'Usage: owner [create|id|recover]' >&2; exit 2 ;;
esac
[[ -t 0 ]] || { echo 'Owner provisioning requires a private terminal.' >&2; exit 1; }
read -rsp 'Owner enrollment secret (64 random lowercase hex characters): ' token
printf '\n'
[[ $token =~ ^[0-9a-f]{64}$ ]] || { echo 'Invalid enrollment secret.' >&2; exit 1; }
export ALPHA_BOOTSTRAP_TOKEN=$token
unset token

if [[ ${1:-create} == recover ]]; then
    owner=$(psql_alpha -Atc 'SELECT genesis.alpha_owner_id()')
    [[ $owner =~ ^[0-9a-f-]{36}$ ]] || exit 1
    printf 'Recovery replaces the existing passkey and revokes every Cloud session for owner %s.\n' "$owner"
    printf 'Only continue after closing the gateway, stopping the backend and verifying the backup.\n'
    read -rp 'Type the exact owner UUID to confirm: ' confirmed
    [[ $confirmed == "$owner" ]] || { echo 'Recovery cancelled.' >&2; exit 1; }
    export ALPHA_CONFIRMED_OWNER=$confirmed
    psql_alpha -q <<'SQL' >/dev/null 2>&1 || { echo 'Owner recovery refused.' >&2; exit 1; }
\getenv confirmed_owner ALPHA_CONFIRMED_OWNER
\getenv enrollment_token ALPHA_BOOTSTRAP_TOKEN
BEGIN;
SELECT owner_id FROM genesis.alpha_owner WHERE owner_id=:'confirmed_owner'::uuid FOR UPDATE;
SELECT owner_id FROM genesis.accounts WHERE owner_id=:'confirmed_owner'::uuid AND state='active' FOR UPDATE;
SELECT genesis.alpha_owner_id()=:'confirmed_owner'::uuid AS owner_confirmed \gset
\if :owner_confirmed
    UPDATE genesis.auth_sessions SET revoked_at=clock_timestamp()
    WHERE owner_id=:'confirmed_owner'::uuid AND revoked_at IS NULL;
    DELETE FROM genesis.alpha_challenges WHERE owner_id=:'confirmed_owner'::uuid;
    DELETE FROM genesis.alpha_credentials WHERE owner_id=:'confirmed_owner'::uuid;
    UPDATE genesis.alpha_owner SET
        bootstrap_hash=sha256(convert_to(:'enrollment_token','UTF8')),
        bootstrap_expires_at=clock_timestamp()+interval '30 minutes',
        challenge_count=0,
        challenge_window_started_at=clock_timestamp()
    WHERE owner_id=:'confirmed_owner'::uuid;
\else
    SELECT 1/0;
\endif
COMMIT;
SQL
    unset ALPHA_BOOTSTRAP_TOKEN ALPHA_CONFIRMED_OWNER
    printf 'Recovery verified for existing owner; all prior sessions revoked. Enrollment expires in 30 minutes.\n'
    exit 0
fi

psql_alpha -q <<'SQL' >/dev/null 2>&1 || { echo 'Owner creation refused; inspect existing owner privately.' >&2; exit 1; }
\getenv enrollment_token ALPHA_BOOTSTRAP_TOKEN
BEGIN;
LOCK TABLE genesis.alpha_owner IN EXCLUSIVE MODE;
DO $$ BEGIN
    IF EXISTS (SELECT 1 FROM genesis.alpha_owner) OR EXISTS (SELECT 1 FROM genesis.accounts)
    THEN RAISE EXCEPTION 'Owner already exists; no fallback or reset'; END IF;
END $$;
INSERT INTO genesis.accounts(owner_id) VALUES (gen_random_uuid()) RETURNING owner_id \gset
INSERT INTO genesis.alpha_owner(owner_id, bootstrap_hash, bootstrap_expires_at)
VALUES (:'owner_id', sha256(convert_to(:'enrollment_token','UTF8')), clock_timestamp()+interval '30 minutes');
INSERT INTO genesis.entitlements(owner_id, entitlement, valid_until)
VALUES (:'owner_id', 'cloud_sync', clock_timestamp()+interval '90 days');
COMMIT;
SQL
unset ALPHA_BOOTSTRAP_TOKEN
printf 'Owner created. Cloud entitlement explicitly granted for 90 days. Enrollment expires in 30 minutes.\n'
