#!/usr/bin/env bash
# Literal test-only endpoint; uses extracted Debian package toolchain from provision-lab.sh. No production config accepted.
set -euo pipefail
cd "$(dirname "$0")/.."
T=/tmp/mt-toolchain
P=$T/usr/lib/postgresql/17/bin
GHC=$T/usr/lib/ghc/bin/ghc
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
# Both compiler paths use the same disposable PostgreSQL fixture and test entry point.
if [[ ${1:-} == --target-stack ]]; then
  shift
  if (($#)); then
    echo 'Target Stack lab uses its fixed complete test sequence.' >&2
    exit 2
  fi
  export STACK_ROOT=/tmp/mt-stack-root
  # Stack will not create its root underneath a directory owned by another user.
  # Create the private, user-owned root explicitly; do not disable its owner check.
  mkdir -p "$STACK_ROOT"
  [[ -O "$STACK_ROOT" && ! -L "$STACK_ROOT" ]] || {
    echo 'Stack root must be an owned directory, not a symlink.' >&2
    exit 1
  }
  chmod 700 "$STACK_ROOT"
  stack=(env -u LD_LIBRARY_PATH /tmp/mt-stack-bin/stack --no-system-ghc --install-ghc --lock-file error-on-write)
  compiler_version=$("${stack[@]}" exec -- ghc --numeric-version)
  [[ $compiler_version == 9.10.3 ]] || { echo "Unexpected target compiler: $compiler_version" >&2; exit 1; }
  printf 'Target compiler: %s\n' "$compiler_version"
  "${stack[@]}" build --test --no-run-tests --jobs 4
  test_command=("${stack[@]}" test minimaltype-backend:test:foundation-tests --test-arguments '--randomize --seed 731711')
  restore_seed_command=("${stack[@]}" test minimaltype-backend:test:foundation-tests --test-arguments '--match "seeds exact original and verified identity for recovery"')
  identity_http_command=("${stack[@]}" test minimaltype-backend:test:identity-http-tests)
  production_context_command=("${stack[@]}" test minimaltype-backend:test:production-context-tests)
  health_command=("${stack[@]}" exec minimaltype-backend)
  hosted_binary=$("${stack[@]}" path --local-install-root)/bin/minimaltype-alpha
  [[ -x "$hosted_binary" ]] || { echo 'Missing target-stack hosted executable.' >&2; exit 1; }
  hosted_command=(env -u LD_LIBRARY_PATH "$hosted_binary" +RTS -N1 -M256m -RTS)
else
  # Build via native package set, no Cabal dependency download required.
  mkdir -p /tmp/mt-genesis-build/test /tmp/mt-genesis-build/app /tmp/mt-genesis-build/identity-http /tmp/mt-genesis-build/hosted /tmp/mt-genesis-build/prod-context
  packages=(-package aeson -package crypton -package memory -package uuid -package postgresql-simple -package postgresql-libpq -package stm -package hspec -package async -package QuickCheck)
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -itest -outputdir /tmp/mt-genesis-build/test -Wall -Werror=incomplete-patterns -threaded "${packages[@]}" -L"$T/usr/lib/x86_64-linux-gnu" test/Main.hs -o /tmp/mt-genesis-build/tests
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -itest -outputdir /tmp/mt-genesis-build/app -Wall -threaded -package servant-server -package warp -package aeson -L"$T/usr/lib/x86_64-linux-gnu" app/Main.hs -o /tmp/mt-genesis-build/health
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -itest -outputdir /tmp/mt-genesis-build/identity-http -Wall -Werror -threaded "${packages[@]}" -package wai -package warp -package http-types -package network -package process -package servant-server -package tagged -L"$T/usr/lib/x86_64-linux-gnu" test/IdentityHttpLab.hs -o /tmp/mt-genesis-build/identity-http-tests
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -outputdir /tmp/mt-genesis-build/hosted -Wall -Werror -threaded -rtsopts "${packages[@]}" -package wai -package warp -package http-types -package network -package unix -package servant-server -package tagged -L"$T/usr/lib/x86_64-linux-gnu" app/AlphaMain.hs -o /tmp/mt-genesis-build/minimaltype-alpha
  "$GHC" -B"$T/usr/lib/ghc/lib" -isrc -itest -outputdir /tmp/mt-genesis-build/prod-context -Wall -Werror -threaded "${packages[@]}" -package wai -package warp -package http-types -package network -package process -package case-insensitive -package unix -L"$T/usr/lib/x86_64-linux-gnu" test/ProductionContextLab.hs -o /tmp/mt-genesis-build/production-context-tests
  production_context_command=(/tmp/mt-genesis-build/production-context-tests)
  hosted_command=(/tmp/mt-genesis-build/minimaltype-alpha +RTS -N1 -M256m -RTS)
  identity_http_command=(/tmp/mt-genesis-build/identity-http-tests)
  test_command=(/tmp/mt-genesis-build/tests "$@" +RTS -N2)
  restore_seed_command=(/tmp/mt-genesis-build/tests --match 'seeds exact original and verified identity for recovery' +RTS -N2)
  health_command=(/tmp/mt-genesis-build/health)
fi
PGDATA=$(mktemp -d /tmp/mt-genesis-lab.XXXXXX)
cleanup(){ "$P/pg_ctl" -D "$PGDATA" -m immediate -w stop >/dev/null 2>&1 || true; if [[ -n "${health_pid:-}" ]]; then kill "$health_pid" 2>/dev/null || true; fi; rm -rf "$PGDATA"; }
trap cleanup EXIT
"$P/initdb" -D "$PGDATA" -L "$T/usr/share/postgresql/17" --no-locale -E UTF8 --auth-local=trust --auth-host=reject >/dev/null
printf '%s\n' '# synthetic credentials, no remote access' 'host all all 127.0.0.1/32 trust' 'host all all 0.0.0.0/0 reject' 'host all all ::0/0 reject' > "$PGDATA/pg_hba.conf"
"$P/pg_ctl" -D "$PGDATA" -l "$PGDATA/server.log" -o "-k '' -h 127.0.0.1 -p 58717" -w start
psql=("$P/psql" -X -h 127.0.0.1 -p 58717 -v ON_ERROR_STOP=1)
"${psql[@]}" -d postgres -c 'CREATE ROLE genesis_app NOLOGIN NOBYPASSRLS; CREATE ROLE genesis_auth NOLOGIN NOBYPASSRLS; CREATE ROLE mt_app LOGIN NOBYPASSRLS IN ROLE genesis_app; CREATE ROLE mt_auth LOGIN NOBYPASSRLS IN ROLE genesis_auth;'
"${psql[@]}" -d postgres -c 'CREATE DATABASE mt_genesis_lab;'
source scripts/lab-migrations.sh
load_lab_migration_manifest
probe_migration_bundle_drift
initialize_lab_migration_ledger mt_genesis_lab
if apply_lab_migration mt_genesis_lab 002_async_search.sql; then
  echo 'Out-of-order migration unexpectedly applied.' >&2
  exit 1
fi
echo 'PASS rejected migration order gap'

apply_lab_migration mt_genesis_lab 001_core.review.sql
apply_lab_migration mt_genesis_lab 002_async_search.sql
apply_lab_migration mt_genesis_lab 003_identity_capability.sql
# Exercise nonempty upgrade before applying the immutable reference migration.
"${psql[@]}" -d mt_genesis_lab <<'SQL'
INSERT INTO genesis.accounts(owner_id,sync_seq) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed',1);
INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200',1,now(),convert_to('retained after entitlement','UTF8'),26);
INSERT INTO genesis.session_state(owner_id,session_id,revision) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200',1);
INSERT INTO genesis.changes(owner_id,seq,kind,session_id,resource_revision) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed',1,'archived','00000000-0000-4000-8000-000000005200',1);
INSERT INTO genesis.search_jobs(owner_id,session_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200');
SQL
apply_lab_migration mt_genesis_lab 004_archive_reference.sql
"${psql[@]}" -d mt_genesis_lab <<'SQL'
DO $$ BEGIN IF (SELECT archive_seq FROM genesis.originals WHERE owner_id='fba009a3-bdc3-4675-8217-61c259bca6ed') IS DISTINCT FROM 1 THEN RAISE EXCEPTION 'archive migration lost reference'; END IF; END $$;

SQL
# Historical ownership is captured before the additive hardening migration.
"${psql[@]}" -d mt_genesis_lab -c "SELECT p.proname, r.rolsuper FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner WHERE p.oid IN ('genesis.context_token_valid(bytea)'::regprocedure,'genesis.revoke_token(bytea)'::regprocedure)"
# Nonempty identity upgrade: verify the existing account, immutable original and
# a synthetic credential are unchanged by transfer of function ownership.
"${psql[@]}" -d mt_genesis_lab <<'SQL'
INSERT INTO genesis.auth_sessions (
    token_hash, owner_id, family_id, created_at, expires_at, last_seen_at
) VALUES (
    sha256(convert_to(repeat('Z', 64), 'UTF8')),
    'fba009a3-bdc3-4675-8217-61c259bca6ed',
    '00000000-0000-4000-8000-000000005200',
    '2026-01-01T00:00:00Z', '2030-01-01T00:00:00Z', '2026-01-01T00:00:00Z'
);
SQL
apply_lab_migration mt_genesis_lab 005_identity_definer_ownership.sql
"${psql[@]}" -d mt_genesis_lab <<'SQL'
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM genesis.auth_sessions
        WHERE owner_id = 'fba009a3-bdc3-4675-8217-61c259bca6ed'
          AND token_hash = sha256(convert_to(repeat('Z', 64), 'UTF8'))
          AND family_id = '00000000-0000-4000-8000-000000005200'
          AND created_at = '2026-01-01T00:00:00Z'
          AND expires_at = '2030-01-01T00:00:00Z'
          AND last_seen_at = '2026-01-01T00:00:00Z'
          AND revoked_at IS NULL
    ) OR NOT EXISTS (
        SELECT 1
        FROM genesis.originals
        WHERE owner_id = 'fba009a3-bdc3-4675-8217-61c259bca6ed'
          AND session_id = '00000000-0000-4000-8000-000000005200'
          AND archive_seq = 1
          AND original_utf8 = convert_to('retained after entitlement', 'UTF8')
    ) THEN
        RAISE EXCEPTION 'identity definer migration changed retained data';
    END IF;
END;
$$;
\echo PASS identity definer migration preserves existing synthetic credential and original
SQL
# Demonstrate the historical direct-auth authority before narrowing it.
"${psql[@]}" -d mt_genesis_lab <<'SQL'
BEGIN;
SET LOCAL ROLE mt_auth;
INSERT INTO genesis.auth_sessions (
    token_hash, owner_id, family_id, expires_at, last_seen_at
) VALUES (
    sha256(convert_to('synthetic baseline token', 'UTF8')),
    'fba009a3-bdc3-4675-8217-61c259bca6ed',
    gen_random_uuid(), clock_timestamp() + interval '1 day', clock_timestamp()
);
UPDATE genesis.auth_sessions SET last_seen_at = clock_timestamp()
WHERE token_hash = sha256(convert_to('synthetic baseline token', 'UTF8'));
ROLLBACK;
\echo Baseline reproduced: auth role directly inserted and touched a synthetic session
SQL
apply_lab_migration mt_genesis_lab 006_identity_login_challenges.sql
# Nonempty legacy artifact upgrade: migration 007 itself only adds a capability.
"${psql[@]}" -d mt_genesis_lab <<'SQL_UPGRADE'
INSERT INTO genesis.login_challenges
    (challenge_hash, verified_email_candidate, expires_at)
VALUES (
    sha256(convert_to('synthetic pre-maintenance challenge', 'UTF8')),
    'upgrade@example.invalid', '2026-01-01T00:00:00Z'
);
INSERT INTO genesis.login_rate_limits
    (key_kind, key_digest, window_started_at, request_count)
VALUES (
    'caller', sha256(convert_to('synthetic pre-maintenance key', 'UTF8')),
    '2026-01-01T00:00:00Z', 3
);
SQL_UPGRADE
apply_lab_migration mt_genesis_lab 007_identity_artifact_maintenance.sql
"${psql[@]}" -d mt_genesis_lab <<'SQL_UPGRADE'
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM genesis.login_challenges
        WHERE challenge_hash = sha256(convert_to('synthetic pre-maintenance challenge', 'UTF8'))
          AND verified_email_candidate = 'upgrade@example.invalid'
          AND expires_at = '2026-01-01T00:00:00Z' AND used_at IS NULL
    ) OR NOT EXISTS (
        SELECT 1 FROM genesis.login_rate_limits
        WHERE key_kind = 'caller'
          AND key_digest = sha256(convert_to('synthetic pre-maintenance key', 'UTF8'))
          AND window_started_at = '2026-01-01T00:00:00Z' AND request_count = 3
    ) THEN
        RAISE EXCEPTION 'maintenance migration modified preexisting artifacts';
    END IF;
END;
$$;
\echo PASS nonempty maintenance migration preserves existing challenge and rate key
SQL_UPGRADE
"${psql[@]}" -d mt_genesis_lab -c 'CREATE ROLE mt_identity_maintenance LOGIN NOBYPASSRLS IN ROLE genesis_identity_maintenance;'
# Reproduce the historical 30-day issuance versus the 7-day effective cutoff.
"${psql[@]}" -d mt_genesis_lab <<'SQL_EXPIRY'
DO $$
DECLARE
    login_digest bytea := sha256(convert_to('synthetic expiry upgrade challenge', 'UTF8'));
    access_digest bytea := sha256(convert_to('synthetic expiry upgrade access', 'UTF8'));
    issued record;
BEGIN
    IF NOT genesis.issue_login_challenge(
        login_digest, 'expiry-upgrade@example.invalid',
        sha256(convert_to('expiry-upgrade-address', 'UTF8')),
        sha256(convert_to('expiry-upgrade-caller', 'UTF8'))
    ) THEN
        RAISE EXCEPTION 'could not seed pre-expiry-migration challenge';
    END IF;
    SELECT * INTO STRICT issued FROM genesis.redeem_login_challenge(login_digest, access_digest);
    IF NOT EXISTS (
        SELECT 1 FROM genesis.auth_sessions
        WHERE token_hash = access_digest
          AND expires_at = issued.session_expires_at
          AND expires_at - last_seen_at = interval '30 days'
    ) THEN
        RAISE EXCEPTION 'historical 30-day expiry not reproduced';
    END IF;
    UPDATE genesis.auth_sessions SET last_seen_at = clock_timestamp() - interval '169 hours'
    WHERE token_hash = access_digest;
    IF genesis.authenticate_token(access_digest) IS NOT NULL THEN
        RAISE EXCEPTION 'historical idle deadline did not reject credential';
    END IF;
    -- Retain a deterministic nonempty expired legacy credential for upgrade.
    UPDATE genesis.auth_sessions
    SET last_seen_at = '2026-01-01T00:00:00Z', expires_at = '2030-01-01T00:00:00Z'
    WHERE token_hash = access_digest;
END;
$$;
\echo Baseline reproduced: 30-day advertised deadline, authentication denied after 169 hours
SQL_EXPIRY
apply_lab_migration mt_genesis_lab 008_p0_session_deadline.sql
"${psql[@]}" -d mt_genesis_lab <<'SQL_EXPIRY'
DO $$
DECLARE access_digest bytea := sha256(convert_to('synthetic expiry upgrade access', 'UTF8'));
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM genesis.auth_sessions AS session
        JOIN genesis.identities AS identity ON identity.owner_id = session.owner_id
        WHERE session.token_hash = access_digest
          AND session.last_seen_at = '2026-01-01T00:00:00Z'
          AND session.expires_at = '2030-01-01T00:00:00Z'
          AND session.revoked_at IS NULL
          AND identity.issuer = 'magic-link-email-v1'
          AND identity.subject = 'expiry-upgrade@example.invalid'
    ) OR genesis.authenticate_token(access_digest) IS NOT NULL THEN
        RAISE EXCEPTION 'deadline migration changed legacy credential or revived it';
    END IF;
END;
$$;
\echo PASS fixed deadline migration preserves existing expired credential, does not revive it
SQL_EXPIRY
# Ensure the new detail capability preserves a live issued credential as well
# as rejecting the old expired credential from the previous upgrade.
"${psql[@]}" -d mt_genesis_lab <<'SQL_DETAIL'
DO $$
DECLARE
    login_digest bytea := sha256(convert_to('synthetic detail upgrade challenge', 'UTF8'));
    access_digest bytea := sha256(convert_to('synthetic detail upgrade access', 'UTF8'));
    issued record;
BEGIN
    IF NOT genesis.issue_login_challenge(
        login_digest, 'detail-upgrade@example.invalid',
        sha256(convert_to('detail-upgrade-address', 'UTF8')),
        sha256(convert_to('detail-upgrade-caller', 'UTF8'))
    ) THEN RAISE EXCEPTION 'could not seed pre-detail credential'; END IF;
    SELECT * INTO STRICT issued FROM genesis.redeem_login_challenge(login_digest, access_digest);
    IF genesis.authenticate_token(access_digest) IS DISTINCT FROM issued.account_id THEN
        RAISE EXCEPTION 'pre-detail credential does not authenticate';
    END IF;
END;
$$;
SQL_DETAIL
apply_lab_migration mt_genesis_lab 009_authenticated_session_details.sql
"${psql[@]}" -d mt_genesis_lab <<'SQL_DETAIL'
DO $$
DECLARE
    access_digest bytea := sha256(convert_to('synthetic detail upgrade access', 'UTF8'));
    verified record;
BEGIN
    SELECT * INTO STRICT verified FROM genesis.authenticate_session(access_digest);
    IF NOT EXISTS (
        SELECT 1 FROM genesis.auth_sessions
        WHERE owner_id = verified.account_id AND token_hash = access_digest
          AND expires_at = verified.session_expires_at AND revoked_at IS NULL
    ) OR genesis.authenticate_token(access_digest) IS DISTINCT FROM verified.account_id
      OR EXISTS (
        SELECT 1 FROM genesis.authenticate_session(
            sha256(convert_to('synthetic expiry upgrade access', 'UTF8'))
        )
      ) THEN
        RAISE EXCEPTION 'detail migration altered or revived credentials';
    END IF;
END;
$$;
\echo PASS authenticated detail migration preserves active grant and rejects expired legacy token
SQL_DETAIL
# Nonempty upgrade keeps legacy experimental snapshots and all originals.
"${psql[@]}" -d mt_genesis_lab <<'SQL_SNAPSHOT'
INSERT INTO genesis.sync_snapshots(owner_id,snapshot_id,epoch,high_water,expires_at)
SELECT owner_id,'fba009a3-bdc3-4675-8217-61c259bca601',sync_epoch,sync_seq,clock_timestamp()+interval '1 hour'
FROM genesis.accounts WHERE owner_id='fba009a3-bdc3-4675-8217-61c259bca6ed';
INSERT INTO genesis.sync_snapshot_items(owner_id,snapshot_id,ordinal,session_id,state_at_snapshot)
VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','fba009a3-bdc3-4675-8217-61c259bca601',0,'00000000-0000-4000-8000-000000005200','{"legacy":true}');
SQL_SNAPSHOT
apply_lab_migration mt_genesis_lab 010_bounded_snapshot_manifest.sql
"${psql[@]}" -d mt_genesis_lab <<'SQL_SNAPSHOT'
DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM genesis.sync_snapshots WHERE snapshot_id='fba009a3-bdc3-4675-8217-61c259bca601' AND item_count IS NULL)
 OR NOT EXISTS (SELECT 1 FROM genesis.sync_snapshot_items WHERE snapshot_id='fba009a3-bdc3-4675-8217-61c259bca601' AND state_at_snapshot='{"legacy":true}')
 OR NOT EXISTS (SELECT 1 FROM genesis.originals WHERE owner_id='fba009a3-bdc3-4675-8217-61c259bca6ed' AND original_utf8=convert_to('retained after entitlement','UTF8'))
 THEN RAISE EXCEPTION 'snapshot migration altered legacy rows or original'; END IF;
END $$;
\echo PASS additive snapshot migration preserves legacy manifest and exact original
SQL_SNAPSHOT
apply_lab_migration mt_genesis_lab 011_hosted_alpha_identity.sql
# Exercise migration 012 against real nonempty ordinary and hosted-Alpha
# identity state. All identities and original bytes here are synthetic.
"${psql[@]}" -d mt_genesis_lab <<'SQL_PROD_UPGRADE'
INSERT INTO genesis.alpha_owner(owner_id)
VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed');
INSERT INTO genesis.alpha_credentials(owner_id,credential_id,public_key,counter,transports)
VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','c3ludGhldGljLWNyZWQ','c3ludGhldGljLWtleQ',7,ARRAY['internal']);
INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at)
VALUES (sha256(convert_to('synthetic-alpha-pre-prod-upgrade','UTF8')),
        'fba009a3-bdc3-4675-8217-61c259bca6ed',gen_random_uuid(),
        clock_timestamp(),clock_timestamp()+interval '168 hours',clock_timestamp());
INSERT INTO genesis.alpha_session_grants(token_hash)
VALUES (sha256(convert_to('synthetic-alpha-pre-prod-upgrade','UTF8')));
SQL_PROD_UPGRADE
fingerprint_previous_identity() {
  "${psql[@]}" -d mt_genesis_lab -Atq <<'SQL_PROD_FINGERPRINT'
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM genesis.alpha_authenticate_session(
        sha256(convert_to('synthetic-alpha-pre-prod-upgrade','UTF8')))
        WHERE account_id='fba009a3-bdc3-4675-8217-61c259bca6ed')
       OR genesis.authenticate_token(sha256(convert_to('synthetic detail upgrade access','UTF8'))) IS NULL THEN
        RAISE EXCEPTION 'preexisting Alpha or ordinary identity not active';
    END IF;
END $$;
SELECT encode(sha256(convert_to(jsonb_build_array(
    (SELECT jsonb_agg(a ORDER BY a.owner_id) FROM genesis.accounts a),
    (SELECT jsonb_agg(s ORDER BY s.token_hash) FROM genesis.auth_sessions s),
    (SELECT jsonb_agg(o ORDER BY o.owner_id,o.session_id) FROM genesis.originals o),
    (SELECT jsonb_agg(s ORDER BY s.owner_id,s.session_id) FROM genesis.session_state s),
    (SELECT jsonb_agg(o ORDER BY o.owner_id) FROM genesis.alpha_owner o),
    (SELECT jsonb_agg(c ORDER BY c.owner_id) FROM genesis.alpha_credentials c),
    (SELECT jsonb_agg(c ORDER BY c.challenge_hash) FROM genesis.alpha_challenges c),
    (SELECT jsonb_agg(g ORDER BY g.token_hash) FROM genesis.alpha_session_grants g)
)::text,'UTF8')),'hex');
SQL_PROD_FINGERPRINT
}
previous_identity_before=$(fingerprint_previous_identity)
[[ "$previous_identity_before" =~ ^[0-9a-f]{64}$ ]]
apply_lab_migration mt_genesis_lab 012_production_identity_storage.sql
[[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
    echo 'Production identity storage migration changed retained prior state.' >&2; exit 1;
}
echo 'PASS nonempty production identity storage upgrade preserves old Alpha/ordinary sessions, credentials and originals'
apply_lab_migration mt_genesis_lab 012_production_identity_storage.sql
apply_lab_migration mt_genesis_lab 013_preauthorized_initial_onboarding.sql
[[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
    echo 'Initial onboarding migration changed retained prior state.' >&2; exit 1;
}
echo 'PASS nonempty onboarding transition migration preserves old Alpha/ordinary state'
apply_lab_migration mt_genesis_lab 013_preauthorized_initial_onboarding.sql
apply_lab_migration mt_genesis_lab 014_production_session_namespace.sql
[[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
    echo 'Production namespace migration changed retained prior state.' >&2; exit 1;
}
echo 'PASS nonempty namespace upgrade preserves old Alpha/ordinary state'
apply_lab_migration mt_genesis_lab 014_production_session_namespace.sql
apply_lab_migration mt_genesis_lab 015_production_discoverable_authentication.sql
[[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
    echo 'Discoverable authentication migration changed retained prior state.' >&2; exit 1;
}
echo 'PASS nonempty discoverable authentication upgrade preserves old Alpha/ordinary state'
apply_lab_migration mt_genesis_lab 015_production_discoverable_authentication.sql
apply_lab_migration mt_genesis_lab 016_production_stepup_evidence.sql
[[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
    echo 'Stepup evidence migration changed retained prior state.' >&2; exit 1;
}
echo 'PASS nonempty stepup evidence upgrade preserves old Alpha/ordinary state'
apply_lab_migration mt_genesis_lab 016_production_stepup_evidence.sql
apply_lab_migration mt_genesis_lab 017_production_authority_reduction.sql
[[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
    echo 'Authority reduction migration changed retained prior state.' >&2; exit 1;
}
echo 'PASS nonempty authority reduction upgrade preserves old Alpha/ordinary state'
apply_lab_migration mt_genesis_lab 017_production_authority_reduction.sql
apply_lab_migration mt_genesis_lab 018_production_add_credential.sql
[[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
    echo 'Additional credential migration changed retained prior state.' >&2; exit 1;
}
echo 'PASS nonempty additional credential upgrade preserves old Alpha/ordinary state'
apply_lab_migration mt_genesis_lab 018_production_add_credential.sql
apply_lab_migration mt_genesis_lab 019_typed_namespace_capabilities.sql
[[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
    echo 'Typed namespace migration changed retained prior state.' >&2; exit 1;
}
echo 'PASS nonempty typed namespace upgrade preserves old Alpha/ordinary state'
apply_lab_migration mt_genesis_lab 019_typed_namespace_capabilities.sql
apply_lab_migration mt_genesis_lab 020_production_entry_capability.sql
[[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
    echo 'Production entry capability changed retained prior state.' >&2; exit 1;
}
echo 'PASS nonempty production entry capability upgrade preserves old Alpha/ordinary state'
apply_lab_migration mt_genesis_lab 020_production_entry_capability.sql
for capability in 021_production_lifecycle_capability.sql 022_production_credential_list.sql 023_production_session_management.sql 024_production_entry_rate.sql 025_production_preverify_budget.sql 026_production_closure_request.sql 027_production_search_worker.sql 028_private_live_foundation.sql 029_mock_billing_reconciliation.sql; do
    apply_lab_migration mt_genesis_lab "$capability"
    [[ "$(fingerprint_previous_identity)" == "$previous_identity_before" ]] || {
        echo 'Production lifecycle/list capability changed retained prior state.' >&2; exit 1;
    }
    apply_lab_migration mt_genesis_lab "$capability"
done
assert_lab_migrations_complete mt_genesis_lab
echo 'PASS nonempty lifecycle and credential-list upgrades preserve old Alpha/ordinary state'

"${psql[@]}" -d mt_genesis_lab -f test/prod-identity-storage.sql
"${psql[@]}" -d mt_genesis_lab -f test/prod-identity-onboarding.sql
"${psql[@]}" -d mt_genesis_lab -f test/prod-identity-namespace.sql
"${psql[@]}" -d mt_genesis_lab -f test/prod-identity-authentication.sql
"${psql[@]}" -d mt_genesis_lab -f test/prod-stepup-evidence.sql
"${psql[@]}" -d mt_genesis_lab -f test/prod-authority-reduction.sql
"${psql[@]}" -d mt_genesis_lab -f test/prod-add-registration.sql
"${psql[@]}" -d mt_genesis_lab -f test/prod-entry-capability.sql
python3 test/prod-onboarding-concurrency.py
python3 test/prod-authentication-concurrency.py
python3 test/prod-stepup-concurrency.py
python3 test/prod-authority-reduction-concurrency.py
python3 test/prod-add-registration-concurrency.py
probe_interrupted_migration
apply_lab_migration mt_genesis_lab 005_identity_definer_ownership.sql
"${psql[@]}" -d mt_genesis_lab -f test/fixtures.sql
"${psql[@]}" -d mt_genesis_lab -f test/security-definers.sql
"${psql[@]}" -d mt_genesis_lab -f test/login-security.sql
"${psql[@]}" -d mt_genesis_lab -f test/identity-maintenance-security.sql
"${psql[@]}" -d mt_genesis_lab -f test/snapshot-security.sql
"${test_command[@]}"
"${identity_http_command[@]}"
# Test-only disposable login memberships: always clean before restore seed.
"${psql[@]}" -d mt_genesis_lab -f test/prod-context-lab-setup.sql
if "${psql[@]}" -d mt_genesis_lab -f test/prod-tenant-lab-setup.sql && "${psql[@]}" -d mt_genesis_lab -f test/prod-entry-lab-setup.sql && "${psql[@]}" -d mt_genesis_lab -f test/prod-entry-http-lab-setup.sql && MT_CONTEXT_LAB_ADMIN="$(id -un)" "${production_context_command[@]}"; then
    "${psql[@]}" -d mt_genesis_lab -f test/prod-context-lab-cleanup.sql
else
    context_status=$?
    "${psql[@]}" -d mt_genesis_lab -f test/prod-context-lab-cleanup.sql
    exit "$context_status"
fi
# The selected real archive/search case resets the lab and populates an exact
# archive receipt and indexed projection before the recovery drill.
"${restore_seed_command[@]}"
./scripts/verify-lab-restore.sh
# Actual loopback-only Servant health request; no private HTTP handlers.
"${health_command[@]}" & health_pid=$!
for _ in {1..50}; do if curl -sf http://127.0.0.1:8787/api/health; then break; fi; sleep .1; done
printf '\n'
curl -fsS http://127.0.0.1:8787/api/health | python3 -c 'import json,sys; assert json.load(sys.stdin)=={"status":"ok","mode":"foundation-local-only"}; print("PASS Servant health route")'

./scripts/test-hosted-alpha.sh "${hosted_command[@]}"
