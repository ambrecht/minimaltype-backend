-- Synthetic production stepup evidence assertions only.
-- Not a production login/runtime verification and never run against an installed service.
BEGIN;
DO $$
DECLARE
    valid_marker boolean;
BEGIN
    IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
        RAISE EXCEPTION 'production stepup evidence test requires loopback';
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
        RAISE EXCEPTION 'refusing non-lab production stepup evidence test';
    END IF;
    IF valid_marker IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'missing synthetic production stepup evidence marker';
    END IF;
END;
$$;

-- Synthetic current production sessions and independent proof credentials.
INSERT INTO genesis.accounts(owner_id,state) SELECT ('00000000-0000-4000-8000-000000000d0'||n)::uuid,
    CASE WHEN n=3 THEN 'deleting' ELSE 'active' END FROM generate_series(1,3) n;
INSERT INTO genesis.accounts(owner_id)
SELECT '00000000-0000-4000-8000-000000000d04' WHERE NOT EXISTS(SELECT 1 FROM genesis.alpha_owner);
INSERT INTO genesis.alpha_owner(owner_id)
SELECT '00000000-0000-4000-8000-000000000d04' WHERE NOT EXISTS(SELECT 1 FROM genesis.alpha_owner);
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
SELECT ('00000000-0000-4000-8000-000000000d0'||n)::uuid,sha256(convert_to('stepup-handle-'||n,'UTF8'))
    FROM generate_series(1,3) n
UNION ALL SELECT owner_id,sha256(convert_to('stepup-alpha-handle','UTF8')) FROM genesis.alpha_owner;
INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,
    backup_eligible,backup_state,created_at,revoked_at)
VALUES
 (decode('dd01','hex'),'00000000-0000-4000-8000-000000000d01',decode('abcd','hex'),-7,0,false,false,clock_timestamp()-interval '1 day',NULL),
 (decode('dd02','hex'),'00000000-0000-4000-8000-000000000d01',decode('abce','hex'),-7,7,true,false,clock_timestamp()-interval '1 day',NULL),
 (decode('dd03','hex'),'00000000-0000-4000-8000-000000000d01',decode('abcf','hex'),-7,0,false,false,clock_timestamp()-interval '1 day',NULL),
 (decode('dd04','hex'),'00000000-0000-4000-8000-000000000d02',decode('abcd','hex'),-7,0,false,false,clock_timestamp()-interval '1 day',NULL),
 (decode('dd05','hex'),'00000000-0000-4000-8000-000000000d03',decode('abcd','hex'),-7,0,false,false,clock_timestamp()-interval '1 day',NULL),
 (decode('dd06','hex'),'00000000-0000-4000-8000-000000000d01',decode('abcd','hex'),-7,0,false,false,clock_timestamp()-interval '1 day',clock_timestamp());
INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
SELECT decode('dd07','hex'),owner_id,decode('abcd','hex'),-7,0,false,false FROM genesis.alpha_owner;
DO $$
DECLARE
    a uuid:='00000000-0000-4000-8000-000000000d01';
    b uuid:='00000000-0000-4000-8000-000000000d02';
    c uuid:='00000000-0000-4000-8000-000000000d03';
    alpha uuid;
    item record;
    digest bytea;
    observed timestamptz:=date_trunc('milliseconds',clock_timestamp());
    created timestamptz;
BEGIN
    SELECT owner_id INTO STRICT alpha FROM genesis.alpha_owner;
    FOR item IN SELECT * FROM (VALUES
        ('current',a,'dd01'),('alternate',a,'dd03'),('short',a,'dd01'),('foreign',b,'dd04'),
        ('expired',a,'dd01'),('revoked-session',a,'dd01'),('revoked-credential',a,'dd06'),
        ('deleting',c,'dd05'),('ordinary',a,NULL),('alpha',alpha,NULL),('dual',alpha,'dd07')
    ) AS fixtures(label,owner,credential)
    LOOP
        digest:=sha256(convert_to('stepup-token-'||item.label,'UTF8'));
        created:=CASE WHEN item.label='expired' THEN observed-interval '2 hours' ELSE observed END;
        INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at,revoked_at)
        VALUES(digest,item.owner,gen_random_uuid(),created,
            CASE WHEN item.label='expired' THEN observed-interval '1 hour' WHEN item.label='short' THEN observed+interval '45 seconds'
                 ELSE observed+interval '1 hour' END,created,
            CASE WHEN item.label='revoked-session' THEN observed ELSE NULL END);
        IF item.credential IS NOT NULL THEN
            INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id,authenticated_at)
            VALUES(digest,item.owner,decode(item.credential,'hex'),created);
        END IF;
        IF item.label IN ('alpha','dual') THEN INSERT INTO genesis.alpha_session_grants(token_hash) VALUES(digest); END IF;
    END LOOP;
END $$;
CREATE TEMP TABLE stepup_fixture_sessions AS SELECT sha256(convert_to(jsonb_agg(s ORDER BY token_hash)::text,'UTF8')) AS fingerprint
    FROM genesis.auth_sessions s;

-- A historical-shaped stepup ticket without the exact intent cannot authorize.
INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,
    stepup_action,issued_at,expires_at)
VALUES(sha256(convert_to('stepup-unbound','UTF8')),sha256(convert_to('stepup-binding','UTF8')),'stepup',1,
    '00000000-0000-4000-8000-000000000d01',sha256(convert_to('stepup-token-current','UTF8')),'remove-credential',
    statement_timestamp(),statement_timestamp()+interval '4 minutes');

DO $$
DECLARE
    owner_a uuid:='00000000-0000-4000-8000-000000000d01';
    owner_b uuid:='00000000-0000-4000-8000-000000000d02';
    ticket bytea:=sha256(convert_to('stepup-unbound','UTF8'));
    binding bytea:=sha256(convert_to('stepup-binding','UTF8'));
    bearer bytea:=sha256(convert_to('stepup-token-current','UTF8'));
BEGIN
    BEGIN
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash,target_credential_id)
        VALUES(ticket,owner_b,sha256(convert_to('stepup-token-foreign','UTF8')),'remove-credential',binding,decode('dd04','hex'));
        RAISE EXCEPTION 'intent foreign owner/session accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    BEGIN
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash,target_credential_id)
        VALUES(ticket,owner_a,sha256(convert_to('stepup-token-alternate','UTF8')),'remove-credential',binding,decode('dd03','hex'));
        RAISE EXCEPTION 'intent replacement session accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    BEGIN
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash,target_credential_id)
        VALUES(ticket,owner_a,bearer,'remove-credential',sha256(convert_to('wrong-browser','UTF8')),decode('dd03','hex'));
        RAISE EXCEPTION 'intent replacement binding accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    BEGIN
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash,target_credential_id)
        VALUES(ticket,owner_a,bearer,'remove-credential',binding,decode('dd04','hex'));
        RAISE EXCEPTION 'intent foreign target accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    BEGIN
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash)
        VALUES(ticket,owner_a,bearer,'remove-credential',binding);
        RAISE EXCEPTION 'NULL removal target accepted';
    EXCEPTION WHEN check_violation THEN NULL; END;
    BEGIN
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash,target_credential_id)
        VALUES(ticket,owner_a,bearer,'add-credential',binding,decode('dd03','hex'));
        RAISE EXCEPTION 'nonnull addition target accepted';
    EXCEPTION WHEN check_violation THEN NULL; END;
    BEGIN
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash)
        VALUES(ticket,owner_a,bearer,'add-credential',binding);
        RAISE EXCEPTION 'replacement action accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    BEGIN
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash,target_credential_id)
        VALUES(ticket,owner_a,bearer,'authenticate','remove-credential',binding,decode('dd03','hex'));
        RAISE EXCEPTION 'replacement purpose accepted';
    EXCEPTION WHEN check_violation THEN NULL; END;
END $$;

SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE
    bearer bytea:=sha256(convert_to('stepup-token-current','UTF8'));
    ticket bytea:=sha256(convert_to('stepup-live','UTF8'));
    second_ticket bytea:=sha256(convert_to('stepup-second','UTF8'));
    binding bytea:=sha256(convert_to('stepup-binding','UTF8'));
    handle_a bytea:=sha256(convert_to('stepup-handle-1','UTF8'));
    verifier bytea:=decode('dd02','hex');
    target bytea:=decode('dd03','hex');
    grant_a bytea:=sha256(convert_to('stepup-grant-a','UTF8'));
    grant_b bytea:=sha256(convert_to('stepup-grant-b','UTF8'));
    label text;
BEGIN
    FOREACH label IN ARRAY ARRAY['ordinary','alpha','dual','expired','revoked-session','revoked-credential','deleting','unknown'] LOOP
        IF genesis.prod_issue_stepup_challenge(sha256(convert_to('stepup-token-'||label,'UTF8')),ticket,binding,1,'remove-credential',target)
        THEN RAISE EXCEPTION 'invalid current namespace/session admitted'; END IF;
    END LOOP;
    IF genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'remove-credential',decode('dd04','hex'))
       OR genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'remove-credential',decode('dd06','hex'))
       OR genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'remove-credential',NULL)
       OR genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'add-credential',target)
       OR genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'export',NULL)
       OR genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'delete-account',NULL)
       OR genesis.prod_issue_stepup_challenge(bearer,ticket,binding,2,'remove-credential',target)
    THEN RAISE EXCEPTION 'foreign/revoked/invalid target or unsupported action admitted'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,sha256(convert_to('stepup-unbound','UTF8')),binding,1,
            'remove-credential',target,verifier,handle_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,sha256(convert_to('stepup-unbound','UTF8')),binding,1,
            'remove-credential',target,verifier,handle_a,7,8,true,false,true,true,grant_a))
    THEN RAISE EXCEPTION 'unbound historical-shaped stepup ticket authorized'; END IF;
    IF NOT genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'remove-credential',target)
    THEN RAISE EXCEPTION 'valid action-bound challenge denied'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a)
        WHERE public_key_cose=decode('abce','hex') AND sign_count=7 AND backup_eligible AND NOT backup_state)
    THEN RAISE EXCEPTION 'valid same-owner independent proof credential missing'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(sha256(convert_to('stepup-token-alternate','UTF8')),
            ticket,binding,1,'remove-credential',target,verifier,handle_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(sha256(convert_to('stepup-token-foreign','UTF8')),
            ticket,binding,1,'remove-credential',target,verifier,handle_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,binding,1,'remove-credential',decode('dd01','hex'),verifier,handle_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,binding,1,'revoke-all',NULL,verifier,handle_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,decode('00','hex'),1,'remove-credential',target,verifier,handle_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,binding,2,'remove-credential',target,verifier,handle_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,binding,1,'remove-credential',target,decode('dd04','hex'),
            sha256(convert_to('stepup-handle-2','UTF8'))))
    THEN RAISE EXCEPTION 'metadata returned wrong session/owner/action/target/browser/credential'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a,
            7,8,true,false,true,false,grant_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a,
            7,8,true,false,true,NULL,grant_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',decode('dd01','hex'),verifier,handle_a,
            7,8,true,false,true,true,grant_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'revoke-all',NULL,verifier,handle_a,
            7,8,true,false,true,true,grant_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(sha256(convert_to('stepup-token-alternate','UTF8')),ticket,binding,1,
            'remove-credential',target,verifier,handle_a,7,8,true,false,true,true,grant_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',target,decode('dd04','hex'),
            sha256(convert_to('stepup-handle-2','UTF8')),0,0,false,false,false,true,grant_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a,
            6,8,true,false,true,true,grant_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a,
            7,7,true,false,true,true,grant_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a,
            7,8,false,false,false,true,grant_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a,
            7,8,true,true,false,true,grant_a))
    THEN RAISE EXCEPTION 'invalid UV/intent/session/credential/CAS result admitted'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a)
        WHERE sign_count=7 AND NOT backup_state)
    THEN RAISE EXCEPTION 'donor or counter/BS changed after negative results'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a,
            7,8,true,false,true,true,grant_a) WHERE account_id='00000000-0000-4000-8000-000000000d01' AND proof_expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'valid verified stepup denied'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a))
       OR EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',target,verifier,handle_a,
            8,9,true,true,true,true,grant_b))
    THEN RAISE EXCEPTION 'used stepup ticket replayed'; END IF;
    IF NOT genesis.prod_issue_stepup_challenge(bearer,second_ticket,binding,1,'add-credential',NULL)
    THEN RAISE EXCEPTION 'separate add stepup denied'; END IF;
    BEGIN
        PERFORM genesis.prod_complete_verified_stepup(bearer,second_ticket,binding,1,'add-credential',NULL,verifier,handle_a,
            8,9,true,true,false,true,grant_a);
        RAISE EXCEPTION 'evidence digest collision did not throw';
    EXCEPTION WHEN unique_violation THEN NULL; END;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,second_ticket,binding,1,'add-credential',NULL,verifier,handle_a)
        WHERE sign_count=8 AND backup_state)
    THEN RAISE EXCEPTION 'grant collision mutated credential or consumed ticket'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,second_ticket,binding,1,'add-credential',NULL,verifier,handle_a,
        8,9,true,true,false,true,grant_b)) THEN RAISE EXCEPTION 'fresh grant retry failed'; END IF;
END $$;
RESET ROLE;

-- Short current session limits both ticket and grant; no new bearer.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE bearer bytea:=sha256(convert_to('stepup-token-short','UTF8'));
    ticket bytea:=sha256(convert_to('stepup-short','UTF8'));
    binding bytea:=sha256(convert_to('stepup-binding','UTF8'));
BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'revoke-all',NULL)
    THEN RAISE EXCEPTION 'short live current session challenge failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'revoke-all',NULL,
        decode('dd01','hex'),sha256(convert_to('stepup-handle-1','UTF8')),0,0,false,false,false,true,
        sha256(convert_to('stepup-grant-short','UTF8'))))
    THEN RAISE EXCEPTION 'short live current session evidence failed'; END IF;
END $$;
RESET ROLE;

-- Actual current session revocation after positive lookup must invalidate
-- completion even if another credential remains valid. Roll back fixture.
SAVEPOINT current_revocation;
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE bearer bytea:=sha256(convert_to('stepup-token-alternate','UTF8'));
    ticket bytea:=sha256(convert_to('stepup-session-change','UTF8'));
    binding bytea:=sha256(convert_to('stepup-binding','UTF8'));
BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'revoke-all',NULL)
    THEN RAISE EXCEPTION 'revocation donor challenge denied'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,binding,1,'revoke-all',NULL,
        decode('dd01','hex'),sha256(convert_to('stepup-handle-1','UTF8'))))
    THEN RAISE EXCEPTION 'revocation donor metadata absent'; END IF;
    IF NOT genesis.prod_revoke_session('00000000-0000-4000-8000-000000000d01',bearer)
    THEN RAISE EXCEPTION 'synthetic current session revoke failed'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'revoke-all',NULL,
        decode('dd01','hex'),sha256(convert_to('stepup-handle-1','UTF8')),0,0,false,false,false,true,
        sha256(convert_to('stepup-revoked-grant','UTF8'))))
    THEN RAISE EXCEPTION 'revoked current session still minted stepup evidence'; END IF;
END $$;
RESET ROLE;
ROLLBACK TO SAVEPOINT current_revocation;

-- A target can become inactive after genuine verifier metadata lookup.
SAVEPOINT target_revocation;
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE bearer bytea:=sha256(convert_to('stepup-token-current','UTF8'));
    ticket bytea:=sha256(convert_to('stepup-target-change','UTF8'));
    binding bytea:=sha256(convert_to('stepup-binding','UTF8'));
BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'remove-credential',decode('dd03','hex'))
    THEN RAISE EXCEPTION 'target revocation donor issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_credential(bearer,ticket,binding,1,'remove-credential',decode('dd03','hex'),
        decode('dd01','hex'),sha256(convert_to('stepup-handle-1','UTF8'))))
    THEN RAISE EXCEPTION 'target revocation donor metadata absent'; END IF;
END $$;
RESET ROLE;
UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id=decode('dd03','hex');
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(sha256(convert_to('stepup-token-current','UTF8')),
        sha256(convert_to('stepup-target-change','UTF8')),sha256(convert_to('stepup-binding','UTF8')),1,
        'remove-credential',decode('dd03','hex'),decode('dd01','hex'),sha256(convert_to('stepup-handle-1','UTF8')),
        0,0,false,false,false,true,sha256(convert_to('stepup-target-revoked-grant','UTF8'))))
    THEN RAISE EXCEPTION 'revoked removal target still authorized proof'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('stepup-target-change','UTF8'))
         AND used_at IS NULL AND attempt_count=0 AND expires_at>clock_timestamp())
       OR EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('stepup-target-revoked-grant','UTF8')))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('dd01','hex') AND sign_count=0 AND NOT backup_state)
       OR (SELECT sha256(convert_to(jsonb_agg(s ORDER BY token_hash)::text,'UTF8')) FROM genesis.auth_sessions s)
            IS DISTINCT FROM (SELECT fingerprint FROM stepup_fixture_sessions)
    THEN RAISE EXCEPTION 'target revocation refusal mutated proof/session state'; END IF;
END $$;
ROLLBACK TO SAVEPOINT target_revocation;
\echo PASS stepup target revoked after actual lookup denies evidence

DO $$
DECLARE grant_a bytea:=sha256(convert_to('stepup-grant-a','UTF8'));
BEGIN
    IF (SELECT count(*) FROM genesis.prod_stepup_grants)<>3
       OR (SELECT count(*) FROM genesis.prod_stepup_grants AS proof
           JOIN genesis.prod_stepup_intents AS intent USING(challenge_hash,owner_id,session_token_hash)
           JOIN genesis.prod_ceremonies AS ticket USING(challenge_hash)
           JOIN genesis.auth_sessions AS session ON session.token_hash=proof.session_token_hash
           WHERE proof.expires_at<=ticket.expires_at AND proof.expires_at<=session.expires_at
              AND proof.expires_at<=proof.issued_at+interval '2 minutes' AND proof.consumed_at IS NULL
              AND ticket.used_at IS NOT NULL AND ticket.attempt_count=1)<>3
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants AS proof
           JOIN genesis.prod_stepup_intents AS intent USING(challenge_hash,owner_id,session_token_hash)
           WHERE proof.grant_hash=grant_a AND intent.action='remove-credential'
             AND intent.target_credential_id=decode('dd03','hex') AND proof.verified_credential_id=decode('dd02','hex'))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('dd02','hex') AND sign_count=9 AND NOT backup_state)
       OR (SELECT sha256(convert_to(jsonb_agg(s ORDER BY token_hash)::text,'UTF8')) FROM genesis.auth_sessions s)
            IS DISTINCT FROM (SELECT fingerprint FROM stepup_fixture_sessions)
    THEN RAISE EXCEPTION 'stepup evidence provenance, TTL, counter or unchanged session invariant failed'; END IF;
    BEGIN
        UPDATE genesis.prod_stepup_intents SET target_credential_id=decode('dd01','hex') WHERE challenge_hash=sha256(convert_to('stepup-live','UTF8'));
        RAISE EXCEPTION 'intent target mutable';
    EXCEPTION WHEN check_violation THEN NULL; END;
    BEGIN
        UPDATE genesis.prod_stepup_grants SET verified_credential_id=decode('dd01','hex') WHERE grant_hash=grant_a;
        RAISE EXCEPTION 'grant proof credential mutable';
    EXCEPTION WHEN check_violation THEN NULL; END;
    UPDATE genesis.prod_stepup_grants SET consumed_at=issued_at WHERE grant_hash=grant_a;
    BEGIN
        UPDATE genesis.prod_stepup_grants SET consumed_at=NULL WHERE grant_hash=grant_a;
        RAISE EXCEPTION 'grant consumption reversed';
    EXCEPTION WHEN check_violation THEN NULL; END;
END $$;
\echo PASS action-bound stepup verified-result evidence: exact immutable intent/target/current session/action/browser, UV/CAS, replay/collision, short TTL, revoked session, no new or changed bearer sessions

SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE n integer; bearer bytea:=sha256(convert_to('stepup-token-current','UTF8'));
    binding bytea:=sha256(convert_to('stepup-binding','UTF8'));
BEGIN
    FOR n IN 1..4 LOOP
        IF NOT genesis.prod_issue_stepup_challenge(bearer,sha256(convert_to('stepup-quota-'||n,'UTF8')),binding,1,'revoke-all',NULL)
        THEN RAISE EXCEPTION 'owner stepup active quota denied too early'; END IF;
    END LOOP;
    IF genesis.prod_issue_stepup_challenge(bearer,sha256(convert_to('stepup-quota-over','UTF8')),binding,1,'revoke-all',NULL)
    THEN RAISE EXCEPTION 'owner stepup active quota exceeded'; END IF;
END $$;
RESET ROLE;
\echo PASS stepup issuer owner-lock active intent cap4, not rate-limit acceptance

DO $$
DECLARE
    ticket bytea:=sha256(convert_to('stepup-quota-1','UTF8'));
    bearer bytea:=sha256(convert_to('stepup-token-current','UTF8'));
    digest bytea:=sha256(convert_to('stepup-fk-negative','UTF8'));
    owner_a uuid:='00000000-0000-4000-8000-000000000d01';
    owner_b uuid:='00000000-0000-4000-8000-000000000d02';
BEGIN
    BEGIN
        INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at)
        VALUES(digest,ticket,owner_b,sha256(convert_to('stepup-token-foreign','UTF8')),decode('dd04','hex'),
            statement_timestamp(),statement_timestamp()+interval '1 minute');
        RAISE EXCEPTION 'proof attached to foreign intent owner/session';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    BEGIN
        INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at)
        VALUES(digest,ticket,owner_a,sha256(convert_to('stepup-token-alternate','UTF8')),decode('dd01','hex'),
            statement_timestamp(),statement_timestamp()+interval '1 minute');
        RAISE EXCEPTION 'proof attached to wrong same-owner session';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    BEGIN
        INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at)
        VALUES(digest,ticket,owner_a,bearer,decode('dd04','hex'),statement_timestamp(),statement_timestamp()+interval '1 minute');
        RAISE EXCEPTION 'proof attached to foreign same-intent credential';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
END $$;

DO $$
DECLARE
    role_name text; relation_name text; column_name text; signature text; expected_owner text;
    allowed_select text[]; allowed_insert text[]; allowed_update text[];
    roles text[]:=ARRAY['genesis_app','genesis_auth','genesis_alpha_auth','genesis_identity_maintenance','genesis_prod_identity_api',
        'genesis_prod_context_api','genesis_prod_lookup','genesis_prod_revoker','genesis_prod_issuer','genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer','genesis_prod_bearer_api','genesis_prod_entry_api'];
BEGIN
    FOREACH relation_name IN ARRAY ARRAY['prod_stepup_intents','prod_stepup_grants'] LOOP
        IF NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
            JOIN pg_roles r ON r.oid=c.relowner WHERE n.nspname='genesis' AND c.relname=relation_name
                AND r.rolname='genesis_prod_storage_owner')
           OR EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
              CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
              WHERE n.nspname='genesis' AND c.relname=relation_name AND a.grantee=0)
        THEN RAISE EXCEPTION 'stepup storage owner/PUBLIC ACL unsafe'; END IF;
        FOREACH role_name IN ARRAY roles LOOP
            allowed_select:=CASE WHEN relation_name='prod_stepup_intents' AND role_name IN ('genesis_prod_lookup','genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer')
                THEN ARRAY['challenge_hash','owner_id','session_token_hash','purpose','action','browser_binding_hash','target_credential_id'] || CASE WHEN role_name IN ('genesis_prod_lookup','genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker') THEN ARRAY['target_session_ref'] ELSE ARRAY[]::text[] END
                WHEN relation_name='prod_stepup_grants' AND role_name IN ('genesis_prod_lifecycle_revoker','genesis_prod_add_issuer')
                THEN ARRAY['grant_hash','challenge_hash','owner_id','session_token_hash','verified_credential_id','issued_at','expires_at','consumed_at']
                ELSE ARRAY[]::text[] END;
            allowed_update:=CASE WHEN relation_name='prod_stepup_grants' AND role_name IN ('genesis_prod_lifecycle_revoker','genesis_prod_add_issuer')
                THEN ARRAY['consumed_at'] ELSE ARRAY[]::text[] END;
            allowed_insert:=CASE WHEN relation_name='prod_stepup_intents' AND role_name='genesis_prod_stepup_issuer'
                THEN ARRAY['challenge_hash','owner_id','session_token_hash','purpose','action','browser_binding_hash','target_credential_id','target_session_ref']
                WHEN relation_name='prod_stepup_grants' AND role_name='genesis_prod_stepup_issuer'
                THEN ARRAY['grant_hash','challenge_hash','owner_id','session_token_hash','verified_credential_id','issued_at','expires_at']
                ELSE ARRAY[]::text[] END;
            IF has_table_privilege(role_name,'genesis.'||relation_name,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
            THEN RAISE EXCEPTION 'stepup role gained full table permission'; END IF;
            FOR column_name IN SELECT attname::text FROM pg_attribute WHERE attrelid=('genesis.'||relation_name)::regclass AND attnum>0 AND NOT attisdropped LOOP
                IF has_column_privilege(role_name,'genesis.'||relation_name,column_name,'SELECT') IS DISTINCT FROM (column_name=ANY(allowed_select))
                   OR has_column_privilege(role_name,'genesis.'||relation_name,column_name,'INSERT') IS DISTINCT FROM (column_name=ANY(allowed_insert))
                   OR has_column_privilege(role_name,'genesis.'||relation_name,column_name,'UPDATE') IS DISTINCT FROM (column_name=ANY(allowed_update))
                   OR has_column_privilege(role_name,'genesis.'||relation_name,column_name,'REFERENCES')
                THEN RAISE EXCEPTION 'unexpected stepup exact column privilege'; END IF;
            END LOOP;
        END LOOP;
    END LOOP;
    FOREACH signature IN ARRAY ARRAY['genesis.prod_issue_stepup_challenge(bytea,bytea,bytea,integer,text,bytea)',
        'genesis.prod_stepup_credential(bytea,bytea,bytea,integer,text,bytea,bytea,bytea)',
        'genesis.prod_complete_verified_stepup(bytea,bytea,bytea,integer,text,bytea,bytea,bytea,bigint,bigint,boolean,boolean,boolean,boolean,bytea)'] LOOP
        expected_owner:=CASE WHEN signature LIKE '%stepup_credential%' THEN 'genesis_prod_lookup' ELSE 'genesis_prod_stepup_issuer' END;
        IF NOT EXISTS(SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
            WHERE p.oid=signature::regprocedure AND r.rolname=expected_owner AND p.prosecdef
            AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
           OR EXISTS(SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
            WHERE p.oid=signature::regprocedure AND a.grantee=0)
        THEN RAISE EXCEPTION 'stepup definer owner/search path/PUBLIC unsafe'; END IF;
        FOREACH role_name IN ARRAY roles||ARRAY['genesis_prod_storage_owner'] LOOP
            IF has_function_privilege(role_name,signature,'EXECUTE')
                IS DISTINCT FROM (role_name IN(expected_owner,'genesis_prod_identity_api'))
            THEN RAISE EXCEPTION 'unexpected stepup function execution privilege'; END IF;
        END LOOP;
    END LOOP;
    FOREACH signature IN ARRAY ARRAY['genesis.prod_preserve_stepup_intent()','genesis.prod_preserve_stepup_grant()'] LOOP
        IF NOT EXISTS(SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
            WHERE p.oid=signature::regprocedure AND r.rolname='genesis_prod_storage_owner' AND NOT p.prosecdef
            AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
        THEN RAISE EXCEPTION 'stepup trigger owner/search path unsafe'; END IF;
        FOREACH role_name IN ARRAY roles LOOP
            IF has_function_privilege(role_name,signature,'EXECUTE') THEN RAISE EXCEPTION 'stepup trigger callable'; END IF;
        END LOOP;
    END LOOP;
END $$;
SET LOCAL ROLE genesis_prod_stepup_issuer;
DO $$ BEGIN
    BEGIN
        PERFORM genesis.prod_issue_session_for_verified_credential('00000000-0000-4000-8000-000000000d01',
            decode('dd01','hex'),sha256(convert_to('stepup-should-not-mint','UTF8')));
        RAISE EXCEPTION 'stepup issuer invoked fresh session minting helper';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM token_hash FROM genesis.auth_sessions LIMIT 0;
        RAISE EXCEPTION 'stepup issuer raw session read';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM grant_hash FROM genesis.prod_stepup_grants LIMIT 0;
        RAISE EXCEPTION 'stepup issuer raw evidence lookup';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM original_utf8 FROM genesis.originals LIMIT 0;
        RAISE EXCEPTION 'stepup issuer manuscript read';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET LOCAL ROLE genesis_prod_context_api;
DO $$ BEGIN
    BEGIN
        PERFORM genesis.prod_stepup_credential(NULL,NULL,NULL,1,'revoke-all',NULL,NULL,NULL);
        RAISE EXCEPTION 'context caller invoked stepup verifier metadata';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
\echo PASS stepup exact composite grant FK, restricted NOLOGIN definer/column ACL, no session minting/evidence/manuscript raw access
ROLLBACK;

BEGIN ISOLATION LEVEL REPEATABLE READ;
DO $$
DECLARE
    valid_marker boolean;
BEGIN
    IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
        RAISE EXCEPTION 'production stepup evidence test requires loopback';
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
        RAISE EXCEPTION 'refusing non-lab production stepup evidence test';
    END IF;
    IF valid_marker IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'missing synthetic production stepup evidence marker';
    END IF;
END;
$$;

DO $$
DECLARE selected_owner uuid:=gen_random_uuid(); credential bytea:=decode('dd99','hex');
    bearer bytea:=sha256(convert_to('stepup-rr-live','UTF8')); observed timestamptz:=statement_timestamp();
BEGIN
    INSERT INTO genesis.accounts(owner_id) VALUES(selected_owner);
    INSERT INTO genesis.prod_user_handles(owner_id,user_handle) VALUES(selected_owner,sha256(convert_to('stepup-rr-handle','UTF8')));
    INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
    VALUES(credential,selected_owner,decode('abcd','hex'),-7,0,false,false);
    INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at)
    VALUES(bearer,selected_owner,gen_random_uuid(),observed,observed+interval '1 hour',observed);
    INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id,authenticated_at) VALUES(bearer,selected_owner,credential,observed);
    SET LOCAL ROLE genesis_prod_identity_api;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(bearer)) THEN RAISE EXCEPTION 'RR donor bearer not valid'; END IF;
    IF genesis.prod_issue_stepup_challenge(bearer,sha256(convert_to('stepup-rr-ticket','UTF8')),
        sha256(convert_to('stepup-rr-binding','UTF8')),1,'revoke-all',NULL)
    THEN RAISE EXCEPTION 'stepup quota admitted non-read-committed snapshot'; END IF;
    RESET ROLE;
    IF EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('stepup-rr-ticket','UTF8')))
       OR EXISTS(SELECT 1 FROM genesis.prod_stepup_intents WHERE challenge_hash=sha256(convert_to('stepup-rr-ticket','UTF8')))
    THEN RAISE EXCEPTION 'RR quota refusal left partial ticket/intent'; END IF;
END $$;
\echo PASS stepup owner quota rejects REPEATABLE READ even with live production bearer
ROLLBACK;
