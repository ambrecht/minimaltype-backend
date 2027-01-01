-- Synthetic production discoverable authentication assertions only.
-- Not a production login/runtime verification and never run against an installed service.
BEGIN;
DO $$
DECLARE
    valid_marker boolean;
BEGIN
    IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
        RAISE EXCEPTION 'production discoverable authentication test requires loopback';
    END IF;
    IF current_database() = 'mt_genesis_lab'
       AND to_regclass('public.genesis_migration_lab_marker') IS NOT NULL THEN
        SELECT count(*) = 1 INTO valid_marker FROM public.genesis_migration_lab_marker
        WHERE marker = 'GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY';
    ELSIF current_database() = 'mt_genesis_alpha'
       AND to_regclass('public.prod_identity_fresh_lab_marker') IS NOT NULL THEN
        SELECT count(*) = 1 INTO valid_marker FROM public.prod_identity_fresh_lab_marker
        WHERE marker = 'GENESIS_SYNTHETIC_PROD_STORAGE_FRESH_LAB_ONLY';
    ELSE
        RAISE EXCEPTION 'refusing non-lab production discoverable authentication test';
    END IF;
    IF valid_marker IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'missing synthetic production discoverable authentication marker';
    END IF;
END;
$$;

-- Inert synthetic verifier-result fixtures, never real passkeys.
INSERT INTO genesis.accounts(owner_id,state) SELECT ('00000000-0000-4000-8000-000000000c0'||n)::uuid,
    CASE WHEN n=4 THEN 'deleting' ELSE 'active' END FROM generate_series(1,5) n;
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
SELECT ('00000000-0000-4000-8000-000000000c0'||n)::uuid,
    sha256(convert_to('authentication-handle-'||n,'UTF8')) FROM generate_series(1,5) n;
INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,
    backup_eligible,backup_state,created_at,revoked_at)
VALUES
 (decode('cc01','hex'),'00000000-0000-4000-8000-000000000c01',decode('abcd','hex'),-7,7,true,false,clock_timestamp()-interval '1 day',NULL),
 (decode('cc02','hex'),'00000000-0000-4000-8000-000000000c01',decode('abce','hex'),-257,0,false,false,clock_timestamp()-interval '1 day',NULL),
 (decode('cc03','hex'),'00000000-0000-4000-8000-000000000c02',decode('abcf','hex'),-7,0,true,false,clock_timestamp()-interval '1 day',NULL),
 (decode('cc04','hex'),'00000000-0000-4000-8000-000000000c03',decode('abcd','hex'),-7,1,false,false,clock_timestamp()-interval '1 day',clock_timestamp()),
 (decode('cc05','hex'),'00000000-0000-4000-8000-000000000c04',decode('abcd','hex'),-7,1,false,false,clock_timestamp()-interval '1 day',NULL),
 (decode('cc06','hex'),'00000000-0000-4000-8000-000000000c05',decode('abcd','hex'),-7,1,false,false,clock_timestamp()-interval '1 day',NULL);
INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at)
VALUES (sha256(convert_to('authentication-collision','UTF8')),'00000000-0000-4000-8000-000000000c01',
    gen_random_uuid(),clock_timestamp(),clock_timestamp()+interval '1 hour',clock_timestamp());
INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
VALUES ('00000000-0000-4000-8000-000000000c01',sha256(convert_to('authentication-onboarding-grant','UTF8')),
    clock_timestamp()-interval '10 minutes',clock_timestamp()+interval '10 minutes');
INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,onboarding_grant_hash,issued_at,expires_at)
VALUES (sha256(convert_to('authentication-wrong-purpose','UTF8')),sha256(convert_to('authentication-binding','UTF8')),'register-onboard',1,
    '00000000-0000-4000-8000-000000000c01',sha256(convert_to('authentication-onboarding-grant','UTF8')),
    clock_timestamp()-interval '1 minute',clock_timestamp()+interval '3 minutes');
INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)
VALUES (sha256(convert_to('authentication-expired','UTF8')),sha256(convert_to('authentication-binding','UTF8')),'authenticate',1,
    statement_timestamp()-interval '10 minutes',statement_timestamp()-interval '5 minutes'),
    (sha256(convert_to('authentication-future','UTF8')),sha256(convert_to('authentication-binding','UTF8')),'authenticate',1,
    clock_timestamp()+interval '1 minute',clock_timestamp()+interval '2 minutes');

SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE
    ticket bytea:=sha256(convert_to('authentication-live','UTF8'));
    binding bytea:=sha256(convert_to('authentication-binding','UTF8'));
    handle_a bytea:=sha256(convert_to('authentication-handle-1','UTF8'));
    handle_b bytea:=sha256(convert_to('authentication-handle-2','UTF8'));
    credential_a bytea:=decode('cc01','hex');
    owner_a uuid:='00000000-0000-4000-8000-000000000c01';
    label text;
    token bytea:=sha256(convert_to('authentication-token-a','UTF8'));
BEGIN
    IF NOT genesis.prod_issue_authentication_challenge(ticket,binding,1) THEN
        RAISE EXCEPTION 'anonymous challenge issue failed'; END IF;
    IF genesis.prod_issue_authentication_challenge(ticket,binding,1)
       OR genesis.prod_issue_authentication_challenge(NULL,binding,1)
       OR genesis.prod_issue_authentication_challenge(decode('00','hex'),binding,1)
       OR genesis.prod_issue_authentication_challenge(sha256(convert_to('wrong-policy','UTF8')),binding,2)
       OR genesis.prod_issue_authentication_challenge(sha256(convert_to('wrong-binding','UTF8')),decode('00','hex'),1)
    THEN RAISE EXCEPTION 'duplicate/malformed anonymous challenge admitted'; END IF;
    IF NOT EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,binding,1,credential_a,handle_a)
        WHERE public_key_cose=decode('abcd','hex') AND algorithm=-7 AND sign_count=7 AND backup_eligible AND NOT backup_state)
    THEN RAISE EXCEPTION 'live discoverable metadata missing or wrong'; END IF;
    FOREACH label IN ARRAY ARRAY['wrong-purpose','expired','future','unknown'] LOOP
        IF EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(sha256(convert_to('authentication-'||label,'UTF8')),
            binding,1,credential_a,handle_a))
           OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(sha256(convert_to('authentication-'||label,'UTF8')),
            binding,1,credential_a,handle_a,7,8,true,false,true,token))
        THEN RAISE EXCEPTION 'invalid ceremony admitted'; END IF;
    END LOOP;
    IF EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,binding,1,credential_a,handle_b))
       OR EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,binding,1,decode('cc03','hex'),handle_a))
       OR EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,binding,2,credential_a,handle_a))
       OR EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,decode('00','hex'),1,credential_a,handle_a))
       OR EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,binding,1,decode('cc04','hex'),sha256(convert_to('authentication-handle-3','UTF8'))))
       OR EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,binding,1,decode('cc05','hex'),sha256(convert_to('authentication-handle-4','UTF8'))))
       OR EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,binding,1,decode('00','hex'),handle_a))
    THEN RAISE EXCEPTION 'lookup returned foreign/malformed/revoked/disabled credentials'; END IF;
    IF EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_b,7,8,true,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,decode('cc03','hex'),handle_a,0,0,true,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,2,credential_a,handle_a,7,8,true,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,decode('00','hex'),1,credential_a,handle_a,7,8,true,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,6,8,true,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,7,7,true,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,7,0,true,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,7,8,false,false,false,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,7,8,true,true,false,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,decode('cc02','hex'),handle_a,0,0,false,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,7,4294967296,true,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,NULL,8,true,false,true,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,decode('cc04','hex'),
           sha256(convert_to('authentication-handle-3','UTF8')),1,2,false,false,false,token))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,decode('cc05','hex'),
           sha256(convert_to('authentication-handle-4','UTF8')),1,2,false,false,false,token))
    THEN RAISE EXCEPTION 'verified result bypassed binding/owner/policy/BE/BS/counter/state'; END IF;
    BEGIN
        PERFORM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,7,8,true,false,true,
            sha256(convert_to('authentication-collision','UTF8')));
        RAISE EXCEPTION 'existing ordinary token collision did not throw';
    EXCEPTION WHEN unique_violation THEN NULL; END;
    -- The same genuine donor ticket remains valid after all negatives and
    -- collision; credential counter/BS must have rolled back exactly.
    IF NOT EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,binding,1,credential_a,handle_a)
        WHERE sign_count=7 AND NOT backup_state)
    THEN RAISE EXCEPTION 'failed result altered prior credential state or consumed ticket'; END IF;
    IF NOT EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,
        7,8,true,false,true,token) WHERE account_id=owner_a AND session_expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'valid verified result failed'; END IF;
    IF EXISTS (SELECT 1 FROM genesis.prod_authentication_credential(ticket,binding,1,credential_a,handle_a))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,credential_a,handle_a,
        8,9,true,true,true,sha256(convert_to('authentication-replay','UTF8'))))
       OR NOT EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(token) WHERE account_id=owner_a)
    THEN RAISE EXCEPTION 'replay or production provenance regression'; END IF;
END;
$$;

DO $$
DECLARE
    binding bytea:=sha256(convert_to('authentication-binding','UTF8'));
    handle_a bytea:=sha256(convert_to('authentication-handle-1','UTF8'));
    handle_b bytea:=sha256(convert_to('authentication-handle-2','UTF8'));
    ticket bytea;
    n integer;
BEGIN
    FOR n IN 1..3 LOOP
        ticket:=sha256(convert_to('authentication-zero-'||n,'UTF8'));
        IF NOT genesis.prod_issue_authentication_challenge(ticket,binding,1) THEN
            RAISE EXCEPTION 'distinct zero-counter ticket failed'; END IF;
        IF n=3 THEN
            IF NOT EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,decode('cc02','hex'),handle_a,
                0,0,false,false,false,sha256(convert_to('authentication-zero-token-'||n,'UTF8')))
                WHERE account_id='00000000-0000-4000-8000-000000000c01')
            THEN RAISE EXCEPTION 'second credential for same owner denied'; END IF;
        ELSE
            IF NOT EXISTS (SELECT 1 FROM genesis.prod_complete_verified_authentication(ticket,binding,1,decode('cc03','hex'),handle_b,
                0,0,true,n=2,n=1,sha256(convert_to('authentication-zero-token-'||n,'UTF8')))
                WHERE account_id='00000000-0000-4000-8000-000000000c02')
            THEN RAISE EXCEPTION 'zero/zero distinct ticket or BS update denied'; END IF;
        END IF;
    END LOOP;
END;
$$;
RESET ROLE;

-- Active credential is inspected then actually revoked before finalization.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF NOT genesis.prod_issue_authentication_challenge(sha256(convert_to('authentication-state-change','UTF8')),
        sha256(convert_to('authentication-binding','UTF8')),1) THEN RAISE EXCEPTION 'state-change donor issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_authentication_credential(sha256(convert_to('authentication-state-change','UTF8')),
        sha256(convert_to('authentication-binding','UTF8')),1,decode('cc06','hex'),sha256(convert_to('authentication-handle-5','UTF8'))))
    THEN RAISE EXCEPTION 'state-change donor initially not valid'; END IF;
END $$;
RESET ROLE;
UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id=decode('cc06','hex');
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_complete_verified_authentication(sha256(convert_to('authentication-state-change','UTF8')),
        sha256(convert_to('authentication-binding','UTF8')),1,decode('cc06','hex'),sha256(convert_to('authentication-handle-5','UTF8')),
        1,2,false,false,false,sha256(convert_to('authentication-revoked-token','UTF8'))))
    THEN RAISE EXCEPTION 'credential revoked after lookup still issued'; END IF;
END $$;
RESET ROLE;

-- Acquire valid metadata, then change account state before completion.
SAVEPOINT account_state_change;
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF NOT genesis.prod_issue_authentication_challenge(sha256(convert_to('authentication-account-change','UTF8')),
        sha256(convert_to('authentication-binding','UTF8')),1) THEN RAISE EXCEPTION 'account donor issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_authentication_credential(sha256(convert_to('authentication-account-change','UTF8')),
        sha256(convert_to('authentication-binding','UTF8')),1,decode('cc01','hex'),sha256(convert_to('authentication-handle-1','UTF8'))))
    THEN RAISE EXCEPTION 'account donor initially not valid'; END IF;
END $$;
RESET ROLE;
UPDATE genesis.accounts SET state='deleting' WHERE owner_id='00000000-0000-4000-8000-000000000c01';
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_complete_verified_authentication(sha256(convert_to('authentication-account-change','UTF8')),
        sha256(convert_to('authentication-binding','UTF8')),1,decode('cc01','hex'),sha256(convert_to('authentication-handle-1','UTF8')),
        8,9,true,true,true,sha256(convert_to('authentication-account-disabled-token','UTF8'))))
    THEN RAISE EXCEPTION 'account disabled after lookup still issued'; END IF;
END $$;
RESET ROLE;
ROLLBACK TO SAVEPOINT account_state_change;

-- Verify exact intended state, no ghost/replayed tokens, anonymous rows stay unbound.
DO $$ BEGIN
    IF (SELECT count(*) FROM genesis.prod_session_grants WHERE owner_id IN
        ('00000000-0000-4000-8000-000000000c01','00000000-0000-4000-8000-000000000c02'))<>4
       OR (SELECT count(*) FROM genesis.prod_ceremonies WHERE purpose='authenticate' AND used_at IS NOT NULL AND owner_id IS NULL AND attempt_count=1)<>4
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('cc01','hex') AND sign_count=8 AND backup_state)
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('cc03','hex') AND sign_count=0 AND NOT backup_state)
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('cc06','hex') AND sign_count=1 AND revoked_at IS NOT NULL)
       OR EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('authentication-state-change','UTF8')) AND (used_at IS NOT NULL OR attempt_count<>0))
       OR EXISTS(SELECT 1 FROM genesis.prod_session_grants WHERE token_hash=sha256(convert_to('authentication-collision','UTF8')))
       OR genesis.authenticate_token(sha256(convert_to('authentication-token-a','UTF8'))) IS NOT NULL
       OR EXISTS(SELECT 1 FROM genesis.alpha_authenticate_session(sha256(convert_to('authentication-token-a','UTF8'))))
       OR genesis.authenticate_token(sha256(convert_to('authentication-collision','UTF8'))) IS NULL
    THEN RAISE EXCEPTION 'authentication final exact state/provenance mismatch'; END IF;
END $$;
\echo PASS production discoverable verified-result authentication: scoped metadata, exact handle/credential/binding/purpose/policy/expiry, BE/BS/counter CAS, two owners/multiple credentials, zero/zero distinct, replay/collision rollback, revoked after lookup and namespace

-- A quota caps unused unexpired authenticate tickets, not total storage/rate.
-- Existing live future/unused state-change tickets count; consumed/expired
-- and onboarding tickets do not. Count as owner, then actually issue remainder.
DO $$
DECLARE
    outstanding integer;
    n integer;
    binding bytea:=sha256(convert_to('authentication-binding','UTF8'));
BEGIN
    SELECT count(*) INTO outstanding FROM genesis.prod_ceremonies
    WHERE purpose='authenticate' AND used_at IS NULL AND expires_at>clock_timestamp();
    IF outstanding<>2 THEN RAISE EXCEPTION 'unexpected initial anonymous quota fixture'; END IF;
    SET LOCAL ROLE genesis_prod_identity_api;
    FOR n IN 1..100-outstanding LOOP
        IF NOT genesis.prod_issue_authentication_challenge(sha256(convert_to('authentication-quota-'||n,'UTF8')),binding,1)
        THEN RAISE EXCEPTION 'anonymous quota refused before cap'; END IF;
    END LOOP;
    IF genesis.prod_issue_authentication_challenge(sha256(convert_to('authentication-overquota','UTF8')),binding,1)
    THEN RAISE EXCEPTION 'anonymous storage quota exceeded'; END IF;
    RESET ROLE;
    IF (SELECT count(*) FROM genesis.prod_ceremonies WHERE purpose='authenticate' AND used_at IS NULL AND expires_at>clock_timestamp())<>100
    THEN RAISE EXCEPTION 'anonymous quota count not exact'; END IF;
END;
$$;
\echo PASS anonymous challenge storage cap exactly 100 active tickets, excludes consumed/expired/wrong purpose, not rate-limit acceptance

DO $$
DECLARE
    signature text;
    role_name text;
    expected_owner text;
    scope_roles text[]:=ARRAY['genesis_app','genesis_auth','genesis_alpha_auth','genesis_identity_maintenance',
        'genesis_prod_storage_owner','genesis_prod_issuer','genesis_prod_lookup','genesis_prod_revoker','genesis_prod_context_api','genesis_prod_identity_api','genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer','genesis_prod_bearer_api','genesis_prod_entry_api'];
BEGIN
    FOREACH signature IN ARRAY ARRAY['genesis.prod_issue_authentication_challenge(bytea,bytea,integer)',
        'genesis.prod_authentication_credential(bytea,bytea,integer,bytea,bytea)',
        'genesis.prod_complete_verified_authentication(bytea,bytea,integer,bytea,bytea,bigint,bigint,boolean,boolean,boolean,bytea)'] LOOP
        expected_owner:=CASE WHEN signature LIKE '%authentication_credential%' THEN 'genesis_prod_lookup' ELSE 'genesis_prod_issuer' END;
        IF NOT EXISTS(SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
              WHERE p.oid=signature::regprocedure AND r.rolname=expected_owner AND p.prosecdef
              AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
           OR EXISTS(SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
              WHERE p.oid=signature::regprocedure AND a.grantee=0)
        THEN RAISE EXCEPTION 'unsafe discoverable authentication definer'; END IF;
        FOREACH role_name IN ARRAY scope_roles LOOP
            IF has_function_privilege(role_name,signature,'EXECUTE')
                IS DISTINCT FROM (role_name IN(expected_owner,'genesis_prod_identity_api','genesis_prod_entry_api'))
            THEN RAISE EXCEPTION 'unexpected discoverable capability privilege'; END IF;
        END LOOP;
    END LOOP;
END;
$$;
SET LOCAL ROLE genesis_prod_context_api;
DO $$ BEGIN
    BEGIN
        PERFORM genesis.prod_authentication_credential(sha256(convert_to('authentication-live','UTF8')),
            sha256(convert_to('authentication-binding','UTF8')),1,decode('cc01','hex'),sha256(convert_to('authentication-handle-1','UTF8')));
        RAISE EXCEPTION 'context caller accessed verifier key';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
\echo PASS discoverable identity scoped NOLOGIN definer/EXECUTE, context caller denied verifier metadata
ROLLBACK;

-- Quota must never rely on a stale REPEATABLE READ transaction snapshot.
BEGIN ISOLATION LEVEL REPEATABLE READ;
DO $$
DECLARE
    valid_marker boolean;
BEGIN
    IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
        RAISE EXCEPTION 'production discoverable authentication test requires loopback';
    END IF;
    IF current_database() = 'mt_genesis_lab'
       AND to_regclass('public.genesis_migration_lab_marker') IS NOT NULL THEN
        SELECT count(*) = 1 INTO valid_marker FROM public.genesis_migration_lab_marker
        WHERE marker = 'GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY';
    ELSIF current_database() = 'mt_genesis_alpha'
       AND to_regclass('public.prod_identity_fresh_lab_marker') IS NOT NULL THEN
        SELECT count(*) = 1 INTO valid_marker FROM public.prod_identity_fresh_lab_marker
        WHERE marker = 'GENESIS_SYNTHETIC_PROD_STORAGE_FRESH_LAB_ONLY';
    ELSE
        RAISE EXCEPTION 'refusing non-lab production discoverable authentication test';
    END IF;
    IF valid_marker IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'missing synthetic production discoverable authentication marker';
    END IF;
END;
$$;

SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF genesis.prod_issue_authentication_challenge(sha256(convert_to('authentication-rr','UTF8')),
        sha256(convert_to('authentication-binding','UTF8')),1)
    THEN RAISE EXCEPTION 'quota issuer admitted stale-isolation transaction'; END IF;
END $$;
RESET ROLE;
\echo PASS anonymous quota rejects REPEATABLE READ snapshot
ROLLBACK;
