-- Synthetic verified-result initial onboarding regression. No browser
-- WebAuthn proof, public registration, real credential or runtime service.
BEGIN;
DO $$
DECLARE valid_marker boolean;
BEGIN
    IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
        RAISE EXCEPTION 'production onboarding test requires loopback';
    END IF;
    IF current_database() = 'mt_genesis_lab'
       AND to_regclass('public.genesis_migration_lab_marker') IS NOT NULL THEN
        SELECT count(*) = 1 INTO valid_marker FROM public.genesis_migration_lab_marker
        WHERE marker='GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY';
    ELSIF current_database() = 'mt_genesis_alpha'
       AND to_regclass('public.prod_identity_fresh_lab_marker') IS NOT NULL THEN
        SELECT count(*) = 1 INTO valid_marker FROM public.prod_identity_fresh_lab_marker
        WHERE marker='GENESIS_SYNTHETIC_PROD_STORAGE_FRESH_LAB_ONLY';
    ELSE RAISE EXCEPTION 'refusing non-lab production onboarding test'; END IF;
    IF valid_marker IS DISTINCT FROM true THEN RAISE EXCEPTION 'missing synthetic onboarding marker'; END IF;
END;
$$;

-- Pre-authorized, isolated synthetic provisioning, not a production signup.
INSERT INTO genesis.accounts(owner_id,state)
SELECT ('00000000-0000-4000-8000-000000000a0'||n)::uuid,
       CASE WHEN n=4 THEN 'deleting' ELSE 'active' END FROM generate_series(1,6) n;
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
SELECT ('00000000-0000-4000-8000-000000000a0'||n)::uuid,
       sha256(convert_to('onboarding-handle-'||n,'UTF8')) FROM generate_series(1,6) n;
INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
SELECT ('00000000-0000-4000-8000-000000000a0'||n)::uuid,
       sha256(convert_to('onboarding-grant-'||n,'UTF8')),
       CASE WHEN n=3 THEN clock_timestamp()-interval '10 minutes' ELSE clock_timestamp() END,
       CASE WHEN n=3 THEN clock_timestamp()-interval '5 minutes'
            WHEN n=2 THEN clock_timestamp()+interval '3 minutes'
            ELSE clock_timestamp()+interval '30 minutes'-interval '1 second' END
FROM generate_series(1,6) n;
-- An owner who ever already had a credential cannot use initial onboarding,
-- even when that credential is revoked. Inert bytes are not a real COSE key.
INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,
    backup_eligible,backup_state,created_at,revoked_at)
VALUES (decode('aa05','hex'),'00000000-0000-4000-8000-000000000a05',decode('abcd','hex'),-7,1,
    false,false,clock_timestamp()-interval '1 day',clock_timestamp());
INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at)
VALUES (sha256(convert_to('onboarding-collision-ordinary-token','UTF8')),
    '00000000-0000-4000-8000-000000000a02',gen_random_uuid(),
    clock_timestamp(),clock_timestamp()+interval '168 hours',clock_timestamp());
-- Two storage-shaped but unaccepted tickets for expiry and wrong-purpose
-- negatives. No privileged transition admits these as initial onboarding.
INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,
    owner_id,onboarding_grant_hash,issued_at,expires_at)
VALUES (sha256(convert_to('onboarding-expired-ticket','UTF8')),sha256(convert_to('onboarding-bound-browser','UTF8')),
    'register-onboard',1,'00000000-0000-4000-8000-000000000a06',
    sha256(convert_to('onboarding-grant-6','UTF8')),clock_timestamp()-interval '4 minutes',
    clock_timestamp()-interval '1 minute'),
       (sha256(convert_to('onboarding-deleting-ticket','UTF8')),sha256(convert_to('onboarding-bound-browser','UTF8')),
        'register-onboard',1,'00000000-0000-4000-8000-000000000a04',
        sha256(convert_to('onboarding-grant-4','UTF8')),clock_timestamp(),clock_timestamp()+interval '1 minute');
INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)
VALUES (sha256(convert_to('onboarding-wrong-purpose','UTF8')),sha256(convert_to('onboarding-bound-browser','UTF8')),
    'authenticate',1,clock_timestamp(),clock_timestamp()+interval '5 minutes'-interval '1 second');

SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE
    owner_a uuid := '00000000-0000-4000-8000-000000000a01';
    owner_b uuid := '00000000-0000-4000-8000-000000000a02';
    grant_a bytea := sha256(convert_to('onboarding-grant-1','UTF8'));
    grant_b bytea := sha256(convert_to('onboarding-grant-2','UTF8'));
    handle_a bytea := sha256(convert_to('onboarding-handle-1','UTF8'));
    handle_b bytea := sha256(convert_to('onboarding-handle-2','UTF8'));
    challenge_a bytea := sha256(convert_to('onboarding-challenge-a','UTF8'));
    challenge_b bytea := sha256(convert_to('onboarding-challenge-b','UTF8'));
    binding_hash bytea := sha256(convert_to('onboarding-bound-browser','UTF8'));
    good_credential bytea := decode('aa01','hex');
    inert_key bytea := decode('ab01','hex');
    rejected_digest bytea := sha256(convert_to('onboarding-rejected-digest','UTF8'));
    ticket record;
    n integer;
BEGIN
    IF current_user <> 'genesis_prod_identity_api' THEN RAISE EXCEPTION 'not scoped synthetic caller role'; END IF;
    IF EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(
        sha256(convert_to('unknown-grant','UTF8')),challenge_a,binding_hash,1))
       OR EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(NULL,challenge_a,binding_hash,1))
       OR EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(grant_a,challenge_a,binding_hash,2))
       OR EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(grant_a,challenge_a,decode('00','hex'),1))
       OR EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(
        sha256(convert_to('onboarding-grant-3','UTF8')),challenge_a,binding_hash,1))
       OR EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(
        sha256(convert_to('onboarding-grant-4','UTF8')),challenge_a,binding_hash,1))
       OR EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(
        sha256(convert_to('onboarding-grant-5','UTF8')),challenge_a,binding_hash,1))
       THEN RAISE EXCEPTION 'invalid, expired, deleting, or already enrolled initial grant admitted'; END IF;

    SELECT * INTO STRICT ticket FROM genesis.prod_issue_initial_onboarding_challenge(grant_a,challenge_a,binding_hash,1);
    IF ticket.account_id IS DISTINCT FROM owner_a OR ticket.user_handle IS DISTINCT FROM handle_a THEN
        RAISE EXCEPTION 'valid grant did not resolve exact owner handle';
    END IF;
    IF EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(grant_a,challenge_a,binding_hash,1))
       THEN RAISE EXCEPTION 'duplicate challenge digest issued'; END IF;
    FOR n IN 2..4 LOOP
        IF NOT EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(
            grant_a,sha256(convert_to('onboarding-extra-'||n,'UTF8')),binding_hash,1))
           THEN RAISE EXCEPTION 'valid outstanding challenge unexpectedly refused'; END IF;
    END LOOP;
    IF EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(
        grant_a,sha256(convert_to('onboarding-extra-5','UTF8')),binding_hash,1))
       THEN RAISE EXCEPTION 'same-owner outstanding challenge quota exceeded'; END IF;
    SELECT * INTO STRICT ticket FROM genesis.prod_issue_initial_onboarding_challenge(grant_b,challenge_b,binding_hash,1);
    IF ticket.account_id IS DISTINCT FROM owner_b OR ticket.user_handle IS DISTINCT FROM handle_b THEN
        RAISE EXCEPTION 'another authorized owner was not independently enrolled';
    END IF;

    -- Each denial returns no grant. No unsafe verification assertion can
    -- stand in for the exact authorized owner/handle/binding/purpose/policy.
    IF EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,1,handle_b,good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_b,challenge_a,binding_hash,1,handle_b,good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,sha256(convert_to('foreign-browser','UTF8')),1,handle_a,good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,2,handle_a,good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,sha256(convert_to('onboarding-wrong-purpose','UTF8')),binding_hash,1,handle_a,good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,sha256(convert_to('unknown-challenge','UTF8')),binding_hash,1,handle_a,good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        sha256(convert_to('onboarding-grant-6','UTF8')),sha256(convert_to('onboarding-expired-ticket','UTF8')),
        binding_hash,1,sha256(convert_to('onboarding-handle-6','UTF8')),good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        sha256(convert_to('onboarding-grant-4','UTF8')),sha256(convert_to('onboarding-deleting-ticket','UTF8')),
        binding_hash,1,sha256(convert_to('onboarding-handle-4','UTF8')),good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        sha256(convert_to('unknown-grant','UTF8')),challenge_a,binding_hash,1,handle_a,good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,1,NULL,good_credential,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,1,handle_a,good_credential,inert_key,-8,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,1,handle_a,good_credential,inert_key,-7,4294967296,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,1,handle_a,good_credential,inert_key,-7,0,false,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,1,handle_a,decode('aa05','hex'),inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,1,handle_a,good_credential,inert_key,-7,0,NULL,false,rejected_digest))
       THEN RAISE EXCEPTION 'invalid initial verified-result completed'; END IF;

    -- Must throw on an occupied existing ordinary session hash, not reuse it
    -- or commit credential or consume ticket. Actual state checked as admin
    -- in the next block before safely retrying a fresh digest.
    BEGIN
        PERFORM * FROM genesis.prod_complete_verified_initial_onboarding(
            grant_a,challenge_a,binding_hash,1,handle_a,good_credential,inert_key,-7,0,true,true,
            sha256(convert_to('onboarding-collision-ordinary-token','UTF8')));
        RAISE EXCEPTION 'colliding token digest did not throw';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        PERFORM * FROM genesis.prod_issue_session_for_verified_credential(owner_a,good_credential,rejected_digest);
        RAISE EXCEPTION 'API role called private session issuer';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM genesis.prod_credentials WHERE owner_id='00000000-0000-4000-8000-000000000a01')
       OR EXISTS (SELECT 1 FROM genesis.prod_session_grants WHERE owner_id='00000000-0000-4000-8000-000000000a01')
       OR EXISTS (SELECT 1 FROM genesis.prod_onboarding_grants WHERE owner_id='00000000-0000-4000-8000-000000000a01' AND consumed_at IS NOT NULL)
       OR EXISTS (SELECT 1 FROM genesis.prod_ceremonies WHERE owner_id='00000000-0000-4000-8000-000000000a01'
            AND (used_at IS NOT NULL OR attempt_count <> 0))
       OR NOT EXISTS (SELECT 1 FROM genesis.auth_sessions WHERE
            token_hash=sha256(convert_to('onboarding-collision-ordinary-token','UTF8'))
            AND owner_id='00000000-0000-4000-8000-000000000a02' AND revoked_at IS NULL)
       OR EXISTS (SELECT 1 FROM genesis.prod_session_grants WHERE
            token_hash=sha256(convert_to('onboarding-collision-ordinary-token','UTF8')))
       OR NOT EXISTS (SELECT 1 FROM genesis.prod_ceremonies AS c JOIN genesis.prod_onboarding_grants AS g
            ON c.owner_id=g.owner_id AND c.onboarding_grant_hash=g.grant_hash
            WHERE c.challenge_hash=sha256(convert_to('onboarding-challenge-b','UTF8')) AND c.expires_at=g.expires_at)
       THEN RAISE EXCEPTION 'failed onboarding altered state or ticket outlived its grant'; END IF;
END;
$$;

SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE
    owner_a uuid := '00000000-0000-4000-8000-000000000a01';
    owner_b uuid := '00000000-0000-4000-8000-000000000a02';
    grant_a bytea := sha256(convert_to('onboarding-grant-1','UTF8'));
    grant_b bytea := sha256(convert_to('onboarding-grant-2','UTF8'));
    handle_a bytea := sha256(convert_to('onboarding-handle-1','UTF8'));
    handle_b bytea := sha256(convert_to('onboarding-handle-2','UTF8'));
    challenge_a bytea := sha256(convert_to('onboarding-challenge-a','UTF8'));
    challenge_b bytea := sha256(convert_to('onboarding-challenge-b','UTF8'));
    binding_hash bytea := sha256(convert_to('onboarding-bound-browser','UTF8'));
    credential_a bytea := decode('aa01','hex');
    credential_b bytea := decode('aa02','hex');
    inert_key bytea := decode('ab01','hex');
    token_a bytea := sha256(convert_to('onboarding-fresh-session-a','UTF8'));
    token_b bytea := sha256(convert_to('onboarding-fresh-session-b','UTF8'));
    rejected_digest bytea := sha256(convert_to('onboarding-rejected-digest','UTF8'));
    issued record;
BEGIN
    SELECT * INTO STRICT issued FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,1,handle_a,credential_a,inert_key,-7,0,true,true,token_a);
    IF issued.account_id IS DISTINCT FROM owner_a OR issued.session_expires_at <= clock_timestamp()
        THEN RAISE EXCEPTION 'fresh A grant failed'; END IF;
    IF EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,challenge_a,binding_hash,1,handle_a,credential_a,inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_a,sha256(convert_to('onboarding-extra-2','UTF8')),binding_hash,1,handle_a,
        decode('bb01','hex'),inert_key,-7,0,true,true,rejected_digest))
       OR EXISTS (SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(
        grant_a,sha256(convert_to('onboarding-after-use','UTF8')),binding_hash,1))
       OR EXISTS (SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(
        grant_b,challenge_b,binding_hash,1,handle_b,credential_a,inert_key,-7,0,true,true,rejected_digest))
       THEN RAISE EXCEPTION 'consumed onboarding/replayed ticket or cross-owner credential ID admitted'; END IF;

    SELECT * INTO STRICT issued FROM genesis.prod_complete_verified_initial_onboarding(
        grant_b,challenge_b,binding_hash,1,handle_b,credential_b,inert_key,-257,7,false,false,token_b);
    IF issued.account_id IS DISTINCT FROM owner_b OR issued.session_expires_at <= clock_timestamp()
        THEN RAISE EXCEPTION 'fresh B grant failed'; END IF;
END;
$$;
RESET ROLE;

DO $$
DECLARE
    owner_a uuid := '00000000-0000-4000-8000-000000000a01';
    owner_b uuid := '00000000-0000-4000-8000-000000000a02';
    token_a bytea := sha256(convert_to('onboarding-fresh-session-a','UTF8'));
    token_b bytea := sha256(convert_to('onboarding-fresh-session-b','UTF8'));
BEGIN
    IF (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id IN (owner_a,owner_b)) <> 2
       OR (SELECT count(*) FROM genesis.prod_session_grants AS provenance
            JOIN genesis.auth_sessions AS session USING (owner_id,token_hash)
            JOIN genesis.prod_credentials AS credential USING (owner_id,credential_id)
            WHERE (provenance.owner_id,provenance.token_hash,provenance.credential_id) IN
                ((owner_a,token_a,decode('aa01','hex')),(owner_b,token_b,decode('aa02','hex')))
              AND session.created_at=session.last_seen_at AND session.created_at=provenance.authenticated_at
              AND session.expires_at=genesis.p0_session_deadline(session.created_at)) <> 2
       OR (SELECT count(*) FROM genesis.prod_onboarding_grants
            WHERE owner_id IN (owner_a,owner_b) AND consumed_at IS NOT NULL) <> 2
       OR (SELECT count(*) FROM genesis.prod_ceremonies
            WHERE owner_id IN (owner_a,owner_b) AND used_at IS NOT NULL AND attempt_count=1) <> 2
       OR EXISTS (SELECT 1 FROM genesis.alpha_authenticate_session(token_a))
       OR EXISTS (SELECT 1 FROM genesis.alpha_authenticate_session(token_b))
       OR EXISTS (SELECT 1 FROM genesis.alpha_session_grants WHERE token_hash IN (token_a,token_b))
       OR EXISTS (SELECT 1 FROM genesis.prod_session_grants WHERE token_hash=sha256(convert_to('onboarding-rejected-digest','UTF8')))
       THEN RAISE EXCEPTION 'invalid final production provenance, consumption, deadline or Alpha isolation'; END IF;
    -- 014 isolates marked tokens before any production runtime binding.
    IF EXISTS (SELECT 1 FROM genesis.authenticate_session(token_a))
       OR EXISTS (SELECT 1 FROM genesis.authenticate_session(token_b))
       OR NOT EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(token_a) WHERE account_id=owner_a)
       OR NOT EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(token_b) WHERE account_id=owner_b)
       THEN RAISE EXCEPTION 'production namespace separation failed for actual onboarding issuance'; END IF;
END;
$$;
\echo PASS onboarding-issued production token rejected by ordinary/Alpha and accepted only by production lookup
\echo PASS preauthorized production onboarding: grant/owner/handle/binding/purpose/expiry/policy, max4 outstanding, uniqueness, atomic collision rollback, one-time consumption, fresh hash-only provenance, Alpha namespace unchanged

DO $$
DECLARE
    signature text;
    role_name text;
    entrypoints text[] := ARRAY[
        'genesis.prod_issue_initial_onboarding_challenge(bytea,bytea,bytea,integer)',
        'genesis.prod_complete_verified_initial_onboarding(bytea,bytea,bytea,integer,bytea,bytea,bytea,integer,bigint,boolean,boolean,bytea)'
    ];
    helpers text[] := ARRAY['genesis.prod_lock_active_owner(uuid)',
        'genesis.prod_issue_session_for_verified_credential(uuid,bytea,bytea)'];
    denied_roles text[] := ARRAY['genesis_app','genesis_auth','genesis_alpha_auth','genesis_identity_maintenance',
        'genesis_prod_lookup','genesis_prod_storage_owner','genesis_prod_context_api','genesis_prod_revoker','genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer','genesis_prod_bearer_api','genesis_prod_entry_api'];
BEGIN
    FOREACH signature IN ARRAY entrypoints||helpers LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
            WHERE p.oid=signature::regprocedure AND r.rolname='genesis_prod_issuer'
            AND p.prosecdef AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
           OR EXISTS (SELECT 1 FROM pg_proc p CROSS JOIN LATERAL
                aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
                WHERE p.oid=signature::regprocedure AND a.grantee=0)
           OR has_function_privilege('genesis_prod_identity_api',signature,'EXECUTE')
                IS DISTINCT FROM (signature=ANY(entrypoints)) THEN
            RAISE EXCEPTION 'invalid production onboarding definer owner/search path/EXECUTE boundary';
        END IF;
        FOREACH role_name IN ARRAY denied_roles LOOP
            IF has_function_privilege(role_name,signature,'EXECUTE')
                IS DISTINCT FROM ((role_name IN ('genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer') AND signature='genesis.prod_lock_active_owner(uuid)') OR (role_name='genesis_prod_entry_api' AND signature=ANY(entrypoints))) THEN
                RAISE EXCEPTION 'non-production identity role can execute onboarding';
            END IF;
        END LOOP;
    END LOOP;
    IF has_schema_privilege('genesis_prod_issuer','genesis','CREATE')
       OR EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid OR r.oid=m.member
            WHERE r.rolname IN ('genesis_prod_issuer','genesis_prod_identity_api')) THEN
        RAISE EXCEPTION 'production onboarding role gained CREATE or membership';
    END IF;
END;
$$;
SET LOCAL ROLE genesis_alpha_auth;
DO $$ BEGIN
    BEGIN PERFORM * FROM genesis.prod_issue_initial_onboarding_challenge(decode('00','hex'),decode('00','hex'),decode('00','hex'),1);
        RAISE EXCEPTION 'Alpha role invoked production onboarding';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET LOCAL ROLE genesis_prod_issuer;
DO $$ BEGIN
    BEGIN UPDATE genesis.accounts SET sync_seq=123 WHERE owner_id='00000000-0000-4000-8000-000000000a01';
        RAISE EXCEPTION 'production issuer wrote account state despite lock-only policy';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM original_utf8 FROM genesis.originals LIMIT 0;
        RAISE EXCEPTION 'production issuer read manuscript table';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
\echo PASS production onboarding scoped NOLOGIN definer ACL, no old runtime/Alpha/helper authority or manuscript access
ROLLBACK;
