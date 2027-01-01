-- Synthetic production add registration assertions only.
-- Not a production login/runtime verification and never run against an installed service.
BEGIN;
DO $$
DECLARE
    valid_marker boolean;
BEGIN
    IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
        RAISE EXCEPTION 'production add registration test requires loopback';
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
        RAISE EXCEPTION 'refusing non-lab production add registration test';
    END IF;
    IF valid_marker IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'missing synthetic production add registration marker';
    END IF;
END;
$$;

INSERT INTO genesis.accounts(owner_id) VALUES('00000000-0000-4000-8000-000000000f01'),('00000000-0000-4000-8000-000000000f02');
INSERT INTO genesis.accounts(owner_id)
SELECT '00000000-0000-4000-8000-000000000f03' WHERE NOT EXISTS(SELECT 1 FROM genesis.alpha_owner);
INSERT INTO genesis.alpha_owner(owner_id)
SELECT '00000000-0000-4000-8000-000000000f03' WHERE NOT EXISTS(SELECT 1 FROM genesis.alpha_owner);
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
VALUES('00000000-0000-4000-8000-000000000f01',sha256(convert_to('add-handle-a','UTF8'))),
      ('00000000-0000-4000-8000-000000000f02',sha256(convert_to('add-handle-b','UTF8')));
INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
VALUES(decode('ff01','hex'),'00000000-0000-4000-8000-000000000f01',decode('abcd','hex'),-7,0,false,false),
      (decode('ff02','hex'),'00000000-0000-4000-8000-000000000f01',decode('abce','hex'),-7,7,true,false),
      (decode('ff03','hex'),'00000000-0000-4000-8000-000000000f02',decode('abcd','hex'),-7,0,false,false);
INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq)
SELECT owner_id,gen_random_uuid(),1,clock_timestamp(),convert_to('synthetic add original','UTF8'),length('synthetic add original'),1
FROM genesis.accounts WHERE owner_id IN ('00000000-0000-4000-8000-000000000f01','00000000-0000-4000-8000-000000000f02');
CREATE TEMP TABLE add_original_baseline AS SELECT sha256(convert_to(jsonb_agg(o ORDER BY owner_id,session_id)::text,'UTF8')) AS fingerprint
    FROM genesis.originals o;

DO $$
DECLARE
    a uuid:='00000000-0000-4000-8000-000000000f01';
    b uuid:='00000000-0000-4000-8000-000000000f02';
    alpha uuid; item record; digest bytea;
    observed timestamptz:=date_trunc('milliseconds',clock_timestamp());
BEGIN
    SELECT owner_id INTO STRICT alpha FROM genesis.alpha_owner;
    FOR item IN SELECT * FROM (VALUES
        ('current',a,'ff01'),('alternate',a,'ff02'),('foreign',b,'ff03'),
        ('ordinary',a,NULL),('alpha',alpha,NULL),('dual',a,'ff01')
    ) AS fixtures(label,owner,credential)
    LOOP
        digest:=sha256(convert_to('add-token-'||item.label,'UTF8'));
        INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at)
        VALUES(digest,item.owner,gen_random_uuid(),observed,observed+interval '1 hour',observed);
        IF item.credential IS NOT NULL THEN
            INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id,authenticated_at)
            VALUES(digest,item.owner,decode(item.credential,'hex'),observed);
        END IF;
        IF item.label IN ('alpha','dual') THEN INSERT INTO genesis.alpha_session_grants(token_hash) VALUES(digest); END IF;
    END LOOP;
END $$;
CREATE TEMP TABLE add_session_baseline AS SELECT sha256(convert_to(jsonb_agg(s ORDER BY token_hash)::text,'UTF8')) AS fingerprint
    FROM genesis.auth_sessions s;
CREATE TEMP TABLE add_account_baseline AS SELECT sha256(convert_to(jsonb_agg(a ORDER BY owner_id)::text,'UTF8')) AS fingerprint
    FROM genesis.accounts a;

SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE
    bearer bytea:=sha256(convert_to('add-token-current','UTF8'));
    source_ticket bytea:=sha256(convert_to('add-source-ticket','UTF8'));
    registration_ticket bytea:=sha256(convert_to('add-registration-ticket','UTF8'));
    binding bytea:=sha256(convert_to('add-binding','UTF8'));
    proof bytea:=sha256(convert_to('add-proof','UTF8'));
    wrong_source bytea:=sha256(convert_to('add-wrong-action-ticket','UTF8'));
    wrong_proof bytea:=sha256(convert_to('add-wrong-action-proof','UTF8'));
    handle bytea:=sha256(convert_to('add-handle-a','UTF8'));
    label text;
BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(bearer,source_ticket,binding,1,'add-credential',NULL)
    THEN RAISE EXCEPTION 'add source stepup ticket failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,source_ticket,binding,1,'add-credential',NULL,
        decode('ff02','hex'),handle,7,8,true,false,true,true,proof))
    THEN RAISE EXCEPTION 'add source proof failed'; END IF;
    IF NOT genesis.prod_issue_stepup_challenge(bearer,wrong_source,binding,1,'revoke-all',NULL)
    THEN RAISE EXCEPTION 'wrong-action donor ticket failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,wrong_source,binding,1,'revoke-all',NULL,
        decode('ff01','hex'),handle,0,0,false,false,false,true,wrong_proof))
    THEN RAISE EXCEPTION 'wrong-action genuine donor proof failed'; END IF;
    FOREACH label IN ARRAY ARRAY['alternate','foreign','ordinary','alpha','dual','unknown'] LOOP
        IF EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(sha256(convert_to('add-token-'||label,'UTF8')),
            proof,registration_ticket,binding,1))
        THEN RAISE EXCEPTION 'wrong current session/namespace accepted for addition'; END IF;
    END LOOP;
    IF EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,wrong_proof,registration_ticket,binding,1))
       OR EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,proof,registration_ticket,binding,2))
       OR EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,proof,registration_ticket,decode('00','hex'),1))
       OR EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,decode('00','hex'),registration_ticket,binding,1))
       OR EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,proof,source_ticket,binding,1))
    THEN RAISE EXCEPTION 'wrong proof/action/browser/policy or reused source ticket admitted'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,proof,registration_ticket,binding,1)
        WHERE account_id='00000000-0000-4000-8000-000000000f01' AND user_handle=handle)
    THEN RAISE EXCEPTION 'valid registration ticket/handle failed'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,proof,
        sha256(convert_to('add-second-orphan','UTF8')),binding,1))
       OR EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,proof,registration_ticket,binding,1))
    THEN RAISE EXCEPTION 'same proof assigned a second/repeated ticket'; END IF;
END $$;
RESET ROLE;

-- Direct attempts to delete registration ticket while mapping exists fail
-- deferred FK validation; mapping cannot disappear on ticket-only cleanup.
DO $$ BEGIN
    BEGIN
        DELETE FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('add-registration-ticket','UTF8'));
        SET CONSTRAINTS genesis.prod_add_registration_exact_fk IMMEDIATE;
        RAISE EXCEPTION 'registration-only cleanup erased proof assignment';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    SET CONSTRAINTS genesis.prod_add_registration_exact_fk DEFERRED;
    BEGIN
        UPDATE genesis.prod_add_intents SET source_grant_hash=sha256(convert_to('different-add-grant','UTF8'))
        WHERE registration_challenge_hash=sha256(convert_to('add-registration-ticket','UTF8'));
        RAISE EXCEPTION 'registration mapping mutable';
    EXCEPTION WHEN check_violation THEN NULL; END;
    IF EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('add-second-orphan','UTF8')))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_add_intents WHERE registration_challenge_hash=sha256(convert_to('add-registration-ticket','UTF8')))
    THEN RAISE EXCEPTION 'one-proof mapping or orphan invariant failed'; END IF;
END $$;

-- Pending synthetic intent with mismatched source action. Constraint
-- validation must reject even if all independent IDs exist.
INSERT INTO genesis.prod_ceremonies(challenge_hash,owner_id,session_token_hash,purpose,policy_version,stepup_action,browser_binding_hash,issued_at,expires_at)
VALUES(sha256(convert_to('add-structural-ticket','UTF8')),'00000000-0000-4000-8000-000000000f01',
    sha256(convert_to('add-token-current','UTF8')),'register-add',1,'add-credential',sha256(convert_to('add-binding','UTF8')),
    statement_timestamp(),statement_timestamp()+interval '1 minute');
DO $$
DECLARE ticket bytea:=sha256(convert_to('add-structural-ticket','UTF8'));
    owner_a uuid:='00000000-0000-4000-8000-000000000f01';
    bearer bytea:=sha256(convert_to('add-token-current','UTF8')); binding bytea:=sha256(convert_to('add-binding','UTF8'));
BEGIN
    BEGIN
        INSERT INTO genesis.prod_add_intents(registration_challenge_hash,source_grant_hash,source_challenge_hash,
            owner_id,session_token_hash,browser_binding_hash)
        VALUES(ticket,sha256(convert_to('add-wrong-action-proof','UTF8')),sha256(convert_to('add-wrong-action-ticket','UTF8')),owner_a,bearer,binding);
        SET CONSTRAINTS genesis.prod_add_source_intent_exact_fk IMMEDIATE;
        RAISE EXCEPTION 'non-add source proof structurally accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    SET CONSTRAINTS genesis.prod_add_source_intent_exact_fk DEFERRED;
    BEGIN
        INSERT INTO genesis.prod_add_intents(registration_challenge_hash,source_grant_hash,source_challenge_hash,
            owner_id,session_token_hash,browser_binding_hash)
        VALUES(ticket,sha256(convert_to('add-wrong-action-proof','UTF8')),sha256(convert_to('add-source-ticket','UTF8')),owner_a,bearer,binding);
        RAISE EXCEPTION 'source grant/challenge tuple substituted';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
END $$;

-- Structurally exact but unconsumed/expired/overlong source evidence
-- cannot start additional registration. All are guarded admin fixtures.
DO $$
DECLARE label text; observed timestamptz:=statement_timestamp(); issued timestamptz;
    expires timestamptz; used timestamptz; challenge bytea;
    bearer bytea:=sha256(convert_to('add-token-current','UTF8')); binding bytea:=sha256(convert_to('add-binding','UTF8'));
    owner_a uuid:='00000000-0000-4000-8000-000000000f01';
BEGIN
    FOREACH label IN ARRAY ARRAY['unverified','expired','overlong'] LOOP
        challenge:=sha256(convert_to('add-source-'||label,'UTF8'));
        issued:=CASE WHEN label='expired' THEN observed-interval '10 minutes' ELSE observed-interval '30 seconds' END;
        expires:=issued+interval '5 minutes';
        used:=CASE WHEN label='unverified' THEN NULL ELSE issued+interval '20 seconds' END;
        INSERT INTO genesis.prod_ceremonies(challenge_hash,owner_id,session_token_hash,purpose,policy_version,
            stepup_action,browser_binding_hash,issued_at,expires_at,used_at,attempt_count)
        VALUES(challenge,owner_a,bearer,'stepup',1,'add-credential',binding,issued,expires,used,CASE WHEN used IS NULL THEN 0 ELSE 1 END);
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash)
        VALUES(challenge,owner_a,bearer,'add-credential',binding);
        INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at)
        VALUES(sha256(convert_to('add-proof-'||label,'UTF8')),challenge,owner_a,bearer,decode('ff01','hex'),issued+interval '10 seconds',
            issued+CASE WHEN label='overlong' THEN interval '3 minutes 10 seconds' ELSE interval '1 minute' END);
    END LOOP;
    SET LOCAL ROLE genesis_prod_identity_api;
    FOREACH label IN ARRAY ARRAY['unverified','expired','overlong'] LOOP
        IF EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,sha256(convert_to('add-proof-'||label,'UTF8')),
            sha256(convert_to('add-orphan-'||label,'UTF8')),binding,1))
        THEN RAISE EXCEPTION 'invalid historical/overlong source proof authorized add'; END IF;
    END LOOP;
    RESET ROLE;
    IF EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash IN(
        sha256(convert_to('add-orphan-unverified','UTF8')),sha256(convert_to('add-orphan-expired','UTF8')),sha256(convert_to('add-orphan-overlong','UTF8'))))
    THEN RAISE EXCEPTION 'invalid proof refusal left registration ticket'; END IF;
END $$;
\echo PASS add source consumed-ticket provenance and independent policy1 proof deadline

-- Structurally valid mapping cannot predate the genuinely consumed
-- source proof's verification event, even when both deadlines remain live.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(sha256(convert_to('add-token-current','UTF8')),
        sha256(convert_to('add-causal-source','UTF8')),sha256(convert_to('add-binding','UTF8')),1,'add-credential',NULL)
    THEN RAISE EXCEPTION 'causal donor ticket issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(sha256(convert_to('add-token-current','UTF8')),
        sha256(convert_to('add-causal-source','UTF8')),sha256(convert_to('add-binding','UTF8')),1,'add-credential',NULL,
        decode('ff01','hex'),sha256(convert_to('add-handle-a','UTF8')),0,0,false,false,false,true,sha256(convert_to('add-causal-proof','UTF8'))))
    THEN RAISE EXCEPTION 'causal donor verified result failed'; END IF;
END $$;
RESET ROLE;
INSERT INTO genesis.prod_ceremonies(challenge_hash,owner_id,session_token_hash,purpose,policy_version,stepup_action,browser_binding_hash,issued_at,expires_at)
SELECT sha256(convert_to('add-predated-registration','UTF8')),proof.owner_id,proof.session_token_hash,'register-add',1,'add-credential',
    intent.browser_binding_hash,ticket.used_at-interval '1 second',proof.expires_at
FROM genesis.prod_stepup_grants AS proof JOIN genesis.prod_stepup_intents AS intent ON intent.challenge_hash=proof.challenge_hash
JOIN genesis.prod_ceremonies AS ticket ON ticket.challenge_hash=proof.challenge_hash
WHERE proof.grant_hash=sha256(convert_to('add-causal-proof','UTF8'));
INSERT INTO genesis.prod_add_intents(registration_challenge_hash,source_grant_hash,source_challenge_hash,owner_id,session_token_hash,browser_binding_hash)
SELECT sha256(convert_to('add-predated-registration','UTF8')),proof.grant_hash,proof.challenge_hash,proof.owner_id,proof.session_token_hash,intent.browser_binding_hash
FROM genesis.prod_stepup_grants AS proof JOIN genesis.prod_stepup_intents AS intent ON intent.challenge_hash=proof.challenge_hash
WHERE proof.grant_hash=sha256(convert_to('add-causal-proof','UTF8'));
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF genesis.prod_complete_verified_add_registration(sha256(convert_to('add-token-current','UTF8')),
        sha256(convert_to('add-causal-proof','UTF8')),sha256(convert_to('add-predated-registration','UTF8')),
        sha256(convert_to('add-binding','UTF8')),1,sha256(convert_to('add-handle-a','UTF8')),decode('ff06','hex'),decode('abcd','hex'),-7,0,false,false,true)
    THEN RAISE EXCEPTION 'registration predating source verification admitted'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ff06','hex'))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('add-causal-proof','UTF8')) AND consumed_at IS NULL AND expires_at>clock_timestamp())
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('add-predated-registration','UTF8')) AND used_at IS NULL AND attempt_count=0)
    THEN RAISE EXCEPTION 'predated registration refusal mutated causal donor state'; END IF;
END $$;
\echo PASS registration issued before source UV proof event is denied without mutation

-- Denied add registration should leave the exact valid proof+ticket live,
-- including duplicate global IDs from same and other owners.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE
    bearer bytea:=sha256(convert_to('add-token-current','UTF8')); ticket bytea:=sha256(convert_to('add-registration-ticket','UTF8'));
    binding bytea:=sha256(convert_to('add-binding','UTF8')); proof bytea:=sha256(convert_to('add-proof','UTF8'));
    handle bytea:=sha256(convert_to('add-handle-a','UTF8')); new_id bytea:=decode('ff04','hex'); key bytea:=decode('abcf','hex');
BEGIN
    IF genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,new_id,key,-7,0,true,false,false)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,new_id,key,-7,0,true,false,NULL)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,sha256(convert_to('add-handle-b','UTF8')),new_id,key,-7,0,true,false,true)
       OR genesis.prod_complete_verified_add_registration(sha256(convert_to('add-token-alternate','UTF8')),proof,ticket,binding,1,handle,new_id,key,-7,0,true,false,true)
       OR genesis.prod_complete_verified_add_registration(sha256(convert_to('add-token-foreign','UTF8')),proof,ticket,binding,1,handle,new_id,key,-7,0,true,false,true)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,sha256(convert_to('add-structural-ticket','UTF8')),binding,1,handle,new_id,key,-7,0,true,false,true)
       OR genesis.prod_complete_verified_add_registration(bearer,sha256(convert_to('add-wrong-action-proof','UTF8')),ticket,binding,1,handle,new_id,key,-7,0,true,false,true)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,ticket,decode('00','hex'),1,handle,new_id,key,-7,0,true,false,true)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,2,handle,new_id,key,-7,0,true,false,true)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,new_id,key,-1,0,true,false,true)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,new_id,key,-7,4294967296,true,false,true)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,new_id,key,-7,0,false,true,true)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,decode('ff01','hex'),key,-7,0,true,false,true)
       OR genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,decode('ff03','hex'),key,-7,0,true,false,true)
    THEN RAISE EXCEPTION 'wrong UV/handle/session/proof/ticket/policy/key metadata or duplicate ID accepted'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('add-proof','UTF8'))
            AND consumed_at IS NULL AND expires_at>clock_timestamp())
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('add-registration-ticket','UTF8'))
            AND used_at IS NULL AND attempt_count=0)
       OR EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ff04','hex'))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ff03','hex')
            AND owner_id='00000000-0000-4000-8000-000000000f02')
    THEN RAISE EXCEPTION 'negative registration mutated proof/ticket/credential'; END IF;
END $$;

-- Actual proof credential disabled after registration ticket issue. Current
-- session is independently backed by another active credential.
SAVEPOINT add_proof_revoked;
UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id=decode('ff02','hex');
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF genesis.prod_complete_verified_add_registration(sha256(convert_to('add-token-current','UTF8')),
        sha256(convert_to('add-proof','UTF8')),sha256(convert_to('add-registration-ticket','UTF8')),
        sha256(convert_to('add-binding','UTF8')),1,sha256(convert_to('add-handle-a','UTF8')),decode('ff04','hex'),
        decode('abcf','hex'),-7,0,true,false,true)
    THEN RAISE EXCEPTION 'revoked proof credential allowed additional credential'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ff04','hex'))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('add-proof','UTF8')) AND consumed_at IS NULL)
    THEN RAISE EXCEPTION 'revoked proof refusal caused partial state'; END IF;
END $$;
ROLLBACK TO SAVEPOINT add_proof_revoked;

SAVEPOINT add_current_revoked;
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF NOT genesis.prod_revoke_session('00000000-0000-4000-8000-000000000f01',sha256(convert_to('add-token-current','UTF8')))
    THEN RAISE EXCEPTION 'current revoke fixture failed'; END IF;
    IF genesis.prod_complete_verified_add_registration(sha256(convert_to('add-token-current','UTF8')),
        sha256(convert_to('add-proof','UTF8')),sha256(convert_to('add-registration-ticket','UTF8')),
        sha256(convert_to('add-binding','UTF8')),1,sha256(convert_to('add-handle-a','UTF8')),decode('ff04','hex'),
        decode('abcf','hex'),-7,0,true,false,true)
    THEN RAISE EXCEPTION 'revoked current bearer allowed add'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ff04','hex'))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('add-proof','UTF8')) AND consumed_at IS NULL)
    THEN RAISE EXCEPTION 'current revoke refusal caused partial state'; END IF;
END $$;
ROLLBACK TO SAVEPOINT add_current_revoked;

SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE bearer bytea:=sha256(convert_to('add-token-current','UTF8')); ticket bytea:=sha256(convert_to('add-registration-ticket','UTF8'));
    binding bytea:=sha256(convert_to('add-binding','UTF8')); proof bytea:=sha256(convert_to('add-proof','UTF8'));
    handle bytea:=sha256(convert_to('add-handle-a','UTF8'));
BEGIN
    IF NOT genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,decode('ff04','hex'),
        decode('abcf','hex'),-7,0,true,false,true)
    THEN RAISE EXCEPTION 'same live ticket valid fresh credential retry failed'; END IF;
    IF genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,decode('ff05','hex'),
        decode('abcd','hex'),-7,0,true,false,true)
       OR EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,proof,
          sha256(convert_to('add-consumed-orphan','UTF8')),binding,1))
    THEN RAISE EXCEPTION 'consumed proof/ticket replayed'; END IF;
END $$;

-- Independent owner with one active credential can add a second, without
-- creating an account or changing the bearer.
DO $$
DECLARE bearer bytea:=sha256(convert_to('add-token-foreign','UTF8')); source_ticket bytea:=sha256(convert_to('add-b-source','UTF8'));
    ticket bytea:=sha256(convert_to('add-b-registration','UTF8')); binding bytea:=sha256(convert_to('add-b-binding','UTF8'));
    proof bytea:=sha256(convert_to('add-b-proof','UTF8')); handle bytea:=sha256(convert_to('add-handle-b','UTF8'));
BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(bearer,source_ticket,binding,1,'add-credential',NULL)
       THEN RAISE EXCEPTION 'independent owner source ticket failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,source_ticket,binding,1,'add-credential',NULL,
        decode('ff03','hex'),handle,0,0,false,false,false,true,proof)) THEN RAISE EXCEPTION 'independent proof failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_issue_add_registration_challenge(bearer,proof,ticket,binding,1)
        WHERE account_id='00000000-0000-4000-8000-000000000f02' AND user_handle=handle)
    THEN RAISE EXCEPTION 'independent owner registration issue failed'; END IF;
    IF NOT genesis.prod_complete_verified_add_registration(bearer,proof,ticket,binding,1,handle,decode('ff05','hex'),
        decode('abcd','hex'),-257,0,false,false,true) THEN RAISE EXCEPTION 'independent owner add failed'; END IF;
END $$;
RESET ROLE;

DO $$ BEGIN
    IF (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='00000000-0000-4000-8000-000000000f01')<>3
       OR (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='00000000-0000-4000-8000-000000000f02')<>2
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ff04','hex') AND owner_id='00000000-0000-4000-8000-000000000f01'
           AND public_key_cose=decode('abcf','hex') AND algorithm=-7 AND backup_eligible)
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ff05','hex') AND owner_id='00000000-0000-4000-8000-000000000f02'
           AND public_key_cose=decode('abcd','hex') AND algorithm=-257)
       OR (SELECT count(*) FROM genesis.prod_add_intents AS intent JOIN genesis.prod_stepup_grants AS proof ON proof.grant_hash=intent.source_grant_hash
            JOIN genesis.prod_ceremonies AS ticket ON ticket.challenge_hash=intent.registration_challenge_hash
            WHERE proof.consumed_at IS NOT NULL AND ticket.used_at IS NOT NULL AND ticket.attempt_count=1
              AND intent.source_challenge_hash<>intent.registration_challenge_hash AND ticket.expires_at<=proof.expires_at)<>2
       OR (SELECT sha256(convert_to(jsonb_agg(s ORDER BY token_hash)::text,'UTF8')) FROM genesis.auth_sessions s)
            IS DISTINCT FROM (SELECT fingerprint FROM add_session_baseline)
       OR (SELECT sha256(convert_to(jsonb_agg(a ORDER BY owner_id)::text,'UTF8')) FROM genesis.accounts a)
            IS DISTINCT FROM (SELECT fingerprint FROM add_account_baseline)
       OR (SELECT sha256(convert_to(jsonb_agg(o ORDER BY owner_id,session_id)::text,'UTF8')) FROM genesis.originals o)
            IS DISTINCT FROM (SELECT fingerprint FROM add_original_baseline)
    THEN RAISE EXCEPTION 'additional credential exact state, proof/ticket or retained original/bearer/account invariant failed'; END IF;
END $$;
\echo PASS additional credential registration: exact immutable one-proof/one-ticket, source action/browser/current session/handle/UV, duplicate retry, revoked proof, two owners, atomic credential+proof+ticket, no new accounts/bearers/original changes

-- Ephemeral session cascade can remove both source and registration tickets
-- and mapping together after deferred FK validation; never remove originals.
SAVEPOINT add_cascade;
DELETE FROM genesis.auth_sessions WHERE token_hash=sha256(convert_to('add-token-current','UTF8'));
SET CONSTRAINTS genesis.prod_add_registration_exact_fk,genesis.prod_add_source_intent_exact_fk IMMEDIATE;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_add_intents WHERE registration_challenge_hash=sha256(convert_to('add-registration-ticket','UTF8')))
       OR EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('add-proof','UTF8')))
       OR EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash IN(
            sha256(convert_to('add-source-ticket','UTF8')),sha256(convert_to('add-registration-ticket','UTF8'))))
       OR (SELECT sha256(convert_to(jsonb_agg(o ORDER BY owner_id,session_id)::text,'UTF8')) FROM genesis.originals o)
            IS DISTINCT FROM (SELECT fingerprint FROM add_original_baseline)
    THEN RAISE EXCEPTION 'ephemeral add cascade retained orphan or removed original'; END IF;
END $$;
ROLLBACK TO SAVEPOINT add_cascade;
\echo PASS registration-only purge blocked while assignment exists; guarded synthetic full-session cascade removes ephemeral proof/mapping without originals

DO $$
DECLARE role_name text; signature text; expected_owner text; column_name text;
    roles text[]:=ARRAY['genesis_app','genesis_auth','genesis_alpha_auth','genesis_identity_maintenance','genesis_prod_identity_api',
        'genesis_prod_context_api','genesis_prod_lookup','genesis_prod_revoker','genesis_prod_issuer','genesis_prod_stepup_issuer',
        'genesis_prod_lifecycle_revoker','genesis_prod_add_issuer','genesis_prod_bearer_api','genesis_prod_entry_api'];
BEGIN
    IF NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_roles r ON r.oid=c.relowner
        WHERE n.nspname='genesis' AND c.relname='prod_add_intents' AND r.rolname='genesis_prod_storage_owner')
       OR EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
           CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
           WHERE n.nspname='genesis' AND c.relname='prod_add_intents' AND a.grantee=0)
    THEN RAISE EXCEPTION 'unsafe add intent storage owner/PUBLIC'; END IF;
    FOREACH role_name IN ARRAY roles LOOP
        IF has_table_privilege(role_name,'genesis.prod_add_intents','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
        THEN RAISE EXCEPTION 'add role full-table intent authority'; END IF;
        FOR column_name IN SELECT attname::text FROM pg_attribute WHERE attrelid='genesis.prod_add_intents'::regclass
             AND attnum>0 AND NOT attisdropped LOOP
            IF has_column_privilege(role_name,'genesis.prod_add_intents',column_name,'SELECT') IS DISTINCT FROM (role_name='genesis_prod_add_issuer')
               OR has_column_privilege(role_name,'genesis.prod_add_intents',column_name,'INSERT') IS DISTINCT FROM (role_name='genesis_prod_add_issuer')
               OR has_column_privilege(role_name,'genesis.prod_add_intents',column_name,'UPDATE,REFERENCES')
            THEN RAISE EXCEPTION 'unexpected add intent exact column privilege'; END IF;
        END LOOP;
    END LOOP;
    FOREACH signature IN ARRAY ARRAY['genesis.prod_add_lock_current(uuid,bytea)','genesis.prod_add_lock_verifier(uuid,bytea)',
        'genesis.prod_lock_add_evidence(bytea,bytea,bytea)',
        'genesis.prod_issue_add_registration_challenge(bytea,bytea,bytea,bytea,integer)',
        'genesis.prod_complete_verified_add_registration(bytea,bytea,bytea,bytea,integer,bytea,bytea,bytea,integer,bigint,boolean,boolean,boolean)']
    LOOP
        expected_owner:=CASE WHEN signature LIKE '%prod_add_lock_%' THEN 'genesis_prod_lifecycle_revoker' ELSE 'genesis_prod_add_issuer' END;
        IF NOT EXISTS(SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
            WHERE p.oid=signature::regprocedure AND r.rolname=expected_owner AND p.prosecdef
            AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
           OR EXISTS(SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
            WHERE p.oid=signature::regprocedure AND a.grantee=0)
        THEN RAISE EXCEPTION 'unsafe add definer owner/search path/PUBLIC'; END IF;
        FOREACH role_name IN ARRAY roles||ARRAY['genesis_prod_storage_owner'] LOOP
            IF has_function_privilege(role_name,signature,'EXECUTE')
                IS DISTINCT FROM (role_name=expected_owner
                    OR (role_name='genesis_prod_add_issuer' AND signature LIKE '%prod_add_lock_%')
                    OR (role_name='genesis_prod_identity_api' AND (signature LIKE '%prod_issue_add_registration%' OR signature LIKE '%prod_complete_verified_add_registration%')))
            THEN RAISE EXCEPTION 'unexpected add function scope'; END IF;
        END LOOP;
    END LOOP;
    IF NOT EXISTS(SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
        WHERE p.oid='genesis.prod_preserve_add_intent()'::regprocedure AND r.rolname='genesis_prod_storage_owner'
        AND NOT p.prosecdef AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
    THEN RAISE EXCEPTION 'add intent trigger owner/search path unsafe'; END IF;
    FOREACH role_name IN ARRAY roles LOOP
        IF has_function_privilege(role_name,'genesis.prod_preserve_add_intent()','EXECUTE')
        THEN RAISE EXCEPTION 'add intent trigger callable'; END IF;
    END LOOP;
END $$;
SET LOCAL ROLE genesis_prod_add_issuer;
DO $$ BEGIN
    BEGIN PERFORM token_hash FROM genesis.auth_sessions LIMIT 0;
        RAISE EXCEPTION 'add issuer raw session read';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN UPDATE genesis.auth_sessions SET revoked_at=clock_timestamp() WHERE token_hash=sha256(convert_to('add-token-current','UTF8'));
        RAISE EXCEPTION 'add issuer raw session mutation';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM genesis.prod_issue_session_for_verified_credential('00000000-0000-4000-8000-000000000f01',decode('ff01','hex'),
        sha256(convert_to('add-mint-denied','UTF8')));
        RAISE EXCEPTION 'add issuer minted bearer';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM genesis.prod_revoke_all_sessions(NULL,NULL,NULL);
        RAISE EXCEPTION 'add issuer invoked authority reduction';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM original_utf8 FROM genesis.originals LIMIT 0;
        RAISE EXCEPTION 'add issuer raw manuscript read';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    BEGIN PERFORM genesis.prod_add_lock_current(NULL,NULL);
        RAISE EXCEPTION 'identity API invoked private row-lock helper';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM genesis.prod_lock_add_evidence(NULL,NULL,NULL);
        RAISE EXCEPTION 'identity API invoked private evidence lock helper';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM registration_challenge_hash FROM genesis.prod_add_intents LIMIT 0;
        RAISE EXCEPTION 'identity API raw add mapping lookup';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
\echo PASS add registration NOLOGIN scoped exact permissions, lock helpers private, no session mint/revoke/raw manuscript rights
ROLLBACK;
