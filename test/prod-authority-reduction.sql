-- Synthetic production authority reduction assertions only.
-- Not a production login/runtime verification and never run against an installed service.
BEGIN;
DO $$
DECLARE
    valid_marker boolean;
BEGIN
    IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
        RAISE EXCEPTION 'production authority reduction test requires loopback';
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
        RAISE EXCEPTION 'refusing non-lab production authority reduction test';
    END IF;
    IF valid_marker IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'missing synthetic production authority reduction marker';
    END IF;
END;
$$;

-- Exact synthetic originals and tokens, no real data.
INSERT INTO genesis.accounts(owner_id) VALUES('00000000-0000-4000-8000-000000000e01'),('00000000-0000-4000-8000-000000000e02');
INSERT INTO genesis.accounts(owner_id)
SELECT '00000000-0000-4000-8000-000000000e03' WHERE NOT EXISTS(SELECT 1 FROM genesis.alpha_owner);
INSERT INTO genesis.alpha_owner(owner_id)
SELECT '00000000-0000-4000-8000-000000000e03' WHERE NOT EXISTS(SELECT 1 FROM genesis.alpha_owner);
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
VALUES('00000000-0000-4000-8000-000000000e01',sha256(convert_to('lifecycle-handle-a','UTF8'))),
      ('00000000-0000-4000-8000-000000000e02',sha256(convert_to('lifecycle-handle-b','UTF8')));
INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
VALUES(decode('ee01','hex'),'00000000-0000-4000-8000-000000000e01',decode('abcd','hex'),-7,0,false,false),
      (decode('ee02','hex'),'00000000-0000-4000-8000-000000000e01',decode('abcd','hex'),-7,0,false,false),
      (decode('ee03','hex'),'00000000-0000-4000-8000-000000000e01',decode('abcd','hex'),-7,0,false,false),
      (decode('ee04','hex'),'00000000-0000-4000-8000-000000000e02',decode('abcd','hex'),-7,0,false,false);
INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq)
SELECT owner_id,gen_random_uuid(),1,clock_timestamp(),convert_to('synthetic lifecycle original','UTF8'),length('synthetic lifecycle original'),1
FROM genesis.accounts WHERE owner_id IN ('00000000-0000-4000-8000-000000000e01','00000000-0000-4000-8000-000000000e02');
CREATE TEMP TABLE lifecycle_original_baseline AS SELECT sha256(convert_to(jsonb_agg(o ORDER BY owner_id,session_id)::text,'UTF8')) AS fingerprint
    FROM genesis.originals o;

DO $$
DECLARE
    a uuid:='00000000-0000-4000-8000-000000000e01';
    b uuid:='00000000-0000-4000-8000-000000000e02';
    alpha uuid; item record; digest bytea; created timestamptz;
    observed timestamptz:=date_trunc('milliseconds',clock_timestamp());
BEGIN
    SELECT owner_id INTO STRICT alpha FROM genesis.alpha_owner;
    FOR item IN SELECT * FROM (VALUES
        ('current-a1',a,'ee01',false),('expired-a1',a,'ee01',true),
        ('current-a2',a,'ee02',false),('expired-a2',a,'ee02',true),
        ('foreign',b,'ee04',false),('ordinary',a,NULL,false),('alpha',alpha,NULL,false),
        ('dual',a,'ee01',false)
    ) AS fixtures(label,owner,credential,expired)
    LOOP
        digest:=sha256(convert_to('lifecycle-token-'||item.label,'UTF8'));
        created:=CASE WHEN item.expired THEN observed-interval '2 hours' ELSE observed END;
        INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at)
        VALUES(digest,item.owner,gen_random_uuid(),created,
            CASE WHEN item.expired THEN observed-interval '1 hour' ELSE observed+interval '1 hour' END,created);
        IF item.credential IS NOT NULL THEN
            INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id,authenticated_at)
            VALUES(digest,item.owner,decode(item.credential,'hex'),created);
        END IF;
        IF item.label IN ('alpha','dual') THEN INSERT INTO genesis.alpha_session_grants(token_hash) VALUES(digest); END IF;
    END LOOP;
END $$;
CREATE TEMP TABLE lifecycle_preserved_tokens AS SELECT sha256(convert_to(jsonb_agg(s ORDER BY token_hash)::text,'UTF8')) AS fingerprint
FROM genesis.auth_sessions s WHERE token_hash IN (
    sha256(convert_to('lifecycle-token-foreign','UTF8')),sha256(convert_to('lifecycle-token-ordinary','UTF8')),
    sha256(convert_to('lifecycle-token-alpha','UTF8')),sha256(convert_to('lifecycle-token-dual','UTF8')));

-- Isolated session management evidence: exact historical expired proof with
-- a still-live donor target, expired target, namespace and other-owner denial.
SAVEPOINT session_management;
CREATE TEMP TABLE lifecycle_session_target_refs AS
SELECT CASE token_hash
    WHEN sha256(convert_to('lifecycle-token-current-a1','UTF8')) THEN 'current'
    WHEN sha256(convert_to('lifecycle-token-current-a2','UTF8')) THEN 'target'
    WHEN sha256(convert_to('lifecycle-token-expired-a2','UTF8')) THEN 'expired'
    WHEN sha256(convert_to('lifecycle-token-foreign','UTF8')) THEN 'foreign'
    WHEN sha256(convert_to('lifecycle-token-dual','UTF8')) THEN 'dual' END AS label,session_ref
FROM genesis.prod_session_grants
WHERE token_hash IN (sha256(convert_to('lifecycle-token-current-a1','UTF8')),
    sha256(convert_to('lifecycle-token-current-a2','UTF8')),sha256(convert_to('lifecycle-token-expired-a2','UTF8')),
    sha256(convert_to('lifecycle-token-foreign','UTF8')),sha256(convert_to('lifecycle-token-dual','UTF8')));
GRANT SELECT ON lifecycle_session_target_refs TO genesis_prod_lifecycle_api;
INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,
    stepup_action,issued_at,expires_at,used_at,attempt_count)
VALUES(sha256(convert_to('session-management-stale-ticket','UTF8')),sha256(convert_to('session-management-binding','UTF8')),
    'stepup',1,'00000000-0000-4000-8000-000000000e01',sha256(convert_to('lifecycle-token-current-a1','UTF8')),
    'revoke-session',statement_timestamp()-interval '10 minutes',statement_timestamp()-interval '5 minutes',
    statement_timestamp()-interval '9 minutes',1);
INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash,target_session_ref)
SELECT challenge_hash,owner_id,session_token_hash,stepup_action,browser_binding_hash,session_ref
FROM genesis.prod_ceremonies CROSS JOIN lifecycle_session_target_refs
WHERE challenge_hash=sha256(convert_to('session-management-stale-ticket','UTF8')) AND label='target';
INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at)
SELECT sha256(convert_to('session-management-stale-proof','UTF8')),challenge_hash,owner_id,session_token_hash,decode('ee01','hex'),
    issued_at+interval '30 seconds',used_at+interval '1 minute'
FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('session-management-stale-ticket','UTF8'));
SET LOCAL ROLE genesis_prod_lifecycle_api;
DO $$
DECLARE
    bearer bytea:=sha256(convert_to('lifecycle-token-current-a1','UTF8'));
    proof bytea:=sha256(convert_to('session-management-stale-proof','UTF8'));
    binding bytea:=sha256(convert_to('session-management-binding','UTF8'));
    target bytea; item record;
BEGIN
    SELECT session_ref INTO STRICT target FROM lifecycle_session_target_refs WHERE label='target';
    IF (SELECT count(*) FROM genesis.prod_list_active_sessions(bearer))<>2
       OR (SELECT count(*) FROM genesis.prod_list_active_sessions(bearer) WHERE session_ref=target AND NOT current_session)<>1
       OR EXISTS(SELECT 1 FROM genesis.prod_revoke_other_session(bearer,proof,binding,target))
    THEN RAISE EXCEPTION 'stale session proof accepted or live donor missing'; END IF;
    FOR item IN SELECT * FROM lifecycle_session_target_refs WHERE label IN ('current','expired','foreign','dual') LOOP
        IF genesis.prod_issue_stepup_challenge(bearer,sha256(convert_to('session-denied-'||item.label,'UTF8')),
            binding,1,'revoke-session',item.session_ref)
        THEN RAISE EXCEPTION 'invalid session target accepted'; END IF;
    END LOOP;
    IF EXISTS(SELECT 1 FROM genesis.prod_list_active_sessions(sha256(convert_to('lifecycle-token-ordinary','UTF8'))))
       OR EXISTS(SELECT 1 FROM genesis.prod_list_active_sessions(sha256(convert_to('lifecycle-token-alpha','UTF8'))))
       OR EXISTS(SELECT 1 FROM genesis.prod_list_active_sessions(sha256(convert_to('lifecycle-token-dual','UTF8'))))
       OR has_function_privilege(current_user,'genesis.prod_stepup_target_valid(uuid,bytea,text,bytea)','EXECUTE')
       OR has_column_privilege(current_user,'genesis.prod_session_grants','session_ref','SELECT')
    THEN RAISE EXCEPTION 'session-management namespace/raw predicate authority'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('session-management-stale-proof','UTF8'))
                  AND consumed_at IS NULL AND expires_at<clock_timestamp())
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(sha256(convert_to('lifecycle-token-current-a2','UTF8'))))
       OR EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash IN(
            SELECT sha256(convert_to('session-denied-'||label,'UTF8')) FROM lifecycle_session_target_refs))
    THEN RAISE EXCEPTION 'session-management denial mutated target or evidence'; END IF;
END $$;
ROLLBACK TO SAVEPOINT session_management;
\echo PASS stale proof and expired/current/foreign/dual target negative, legitimate donor remains live

-- Structurally exact but expired historical proof, only synthetic admin fixture.
INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,
    stepup_action,issued_at,expires_at,used_at,attempt_count)
VALUES(sha256(convert_to('lifecycle-expired-ticket','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),
    'stepup',1,'00000000-0000-4000-8000-000000000e01',sha256(convert_to('lifecycle-token-current-a1','UTF8')),
    'remove-credential',statement_timestamp()-interval '10 minutes',statement_timestamp()-interval '5 minutes',
    statement_timestamp()-interval '9 minutes',1);
INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash,target_credential_id)
VALUES(sha256(convert_to('lifecycle-expired-ticket','UTF8')),'00000000-0000-4000-8000-000000000e01',
    sha256(convert_to('lifecycle-token-current-a1','UTF8')),'remove-credential',
    sha256(convert_to('lifecycle-binding','UTF8')),decode('ee03','hex'));
INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at)
SELECT sha256(convert_to('lifecycle-expired-proof','UTF8')),challenge_hash,owner_id,session_token_hash,decode('ee01','hex'),
    issued_at+interval '30 seconds',used_at+interval '1 minute'
FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('lifecycle-expired-ticket','UTF8'));
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-current-a1','UTF8')),
        sha256(convert_to('lifecycle-expired-proof','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),decode('ee03','hex')))
    THEN RAISE EXCEPTION 'expired proof accepted'; END IF;
END $$;
RESET ROLE;

-- FK-valid, consumed-ticket-shaped, but overlong policy1 proof (>2min)
-- independently rejected by the lifecycle consumer even if issuer drifts.
INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,
    stepup_action,issued_at,expires_at,used_at,attempt_count)
VALUES(sha256(convert_to('lifecycle-overlong-ticket','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),
    'stepup',1,'00000000-0000-4000-8000-000000000e01',sha256(convert_to('lifecycle-token-current-a1','UTF8')),
    'remove-credential',statement_timestamp()-interval '30 seconds',statement_timestamp()+interval '4 minutes',
    statement_timestamp()-interval '10 seconds',1);
INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash,target_credential_id)
VALUES(sha256(convert_to('lifecycle-overlong-ticket','UTF8')),'00000000-0000-4000-8000-000000000e01',
    sha256(convert_to('lifecycle-token-current-a1','UTF8')),'remove-credential',
    sha256(convert_to('lifecycle-binding','UTF8')),decode('ee03','hex'));
INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at)
SELECT sha256(convert_to('lifecycle-overlong-proof','UTF8')),challenge_hash,owner_id,session_token_hash,decode('ee01','hex'),
    issued_at+interval '10 seconds',issued_at+interval '3 minutes 10 seconds'
FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to('lifecycle-overlong-ticket','UTF8'));
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-current-a1','UTF8')),
        sha256(convert_to('lifecycle-overlong-proof','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),decode('ee03','hex')))
    THEN RAISE EXCEPTION 'overlong policy1 proof accepted'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('lifecycle-overlong-proof','UTF8')) AND consumed_at IS NULL AND expires_at>clock_timestamp())
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ee03','hex') AND revoked_at IS NULL)
    THEN RAISE EXCEPTION 'overlong proof refusal mutated grant or credential'; END IF;
END $$;
\echo PASS lifecycle consumer independently rejects overlong policy1 evidence

-- Genuine issued proof for removing unused credential (zero revoked sessions).
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE bearer bytea:=sha256(convert_to('lifecycle-token-current-a1','UTF8'));
    ticket bytea:=sha256(convert_to('lifecycle-unused-ticket','UTF8')); binding bytea:=sha256(convert_to('lifecycle-binding','UTF8'));
    proof bytea:=sha256(convert_to('lifecycle-unused-proof','UTF8'));
    handle bytea:=sha256(convert_to('lifecycle-handle-a','UTF8'));
BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'remove-credential',decode('ee03','hex')) THEN
        RAISE EXCEPTION 'unused target ticket issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',decode('ee03','hex'),
        decode('ee02','hex'),handle,0,0,false,false,false,true,proof)) THEN RAISE EXCEPTION 'unused target proof failed'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_remove_credential(bearer,proof,binding,decode('ee01','hex')))
       OR EXISTS(SELECT 1 FROM genesis.prod_revoke_all_sessions(bearer,proof,binding))
       OR EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-current-a2','UTF8')),proof,binding,decode('ee03','hex')))
       OR EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-foreign','UTF8')),proof,binding,decode('ee03','hex')))
       OR EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-ordinary','UTF8')),proof,binding,decode('ee03','hex')))
       OR EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-alpha','UTF8')),proof,binding,decode('ee03','hex')))
       OR EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-dual','UTF8')),proof,binding,decode('ee03','hex')))
       OR EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-expired-a1','UTF8')),proof,binding,decode('ee03','hex')))
       OR EXISTS(SELECT 1 FROM genesis.prod_remove_credential(bearer,proof,decode('00','hex'),decode('ee03','hex')))
       OR EXISTS(SELECT 1 FROM genesis.prod_remove_credential(bearer,decode('00','hex'),binding,decode('ee03','hex')))
       OR EXISTS(SELECT 1 FROM genesis.prod_remove_credential(bearer,proof,binding,NULL))
    THEN RAISE EXCEPTION 'authority reduction accepted wrong action/target/bearer/browser/proof'; END IF;
END $$;
RESET ROLE;

-- An otherwise valid proof cannot survive actual proof-credential revocation.
SAVEPOINT proof_credential_revocation;
UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id=decode('ee02','hex');
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-current-a1','UTF8')),
        sha256(convert_to('lifecycle-unused-proof','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),decode('ee03','hex')))
    THEN RAISE EXCEPTION 'revoked proof credential still authorizes lifecycle'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ee03','hex') AND revoked_at IS NULL)
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('lifecycle-unused-proof','UTF8')) AND consumed_at IS NULL AND expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'revoked proof refusal left mutation'; END IF;
END $$;
ROLLBACK TO SAVEPOINT proof_credential_revocation;

-- Current bearer revoked after genuine proof: another active key/proof
-- cannot substitute for the exact current bearer. Roll back only fixture.
SAVEPOINT current_bearer_revocation;
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF NOT genesis.prod_revoke_session('00000000-0000-4000-8000-000000000e01',sha256(convert_to('lifecycle-token-current-a1','UTF8')))
    THEN RAISE EXCEPTION 'current bearer revocation fixture failed'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-current-a1','UTF8')),
        sha256(convert_to('lifecycle-unused-proof','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),decode('ee03','hex')))
    THEN RAISE EXCEPTION 'current revoked bearer still authorizes lifecycle'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ee03','hex') AND revoked_at IS NULL)
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('lifecycle-unused-proof','UTF8')) AND consumed_at IS NULL AND expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'current revoked bearer refusal mutated proof or target'; END IF;
END $$;
ROLLBACK TO SAVEPOINT current_bearer_revocation;

-- Synthetic forged FK-shaped evidence lacks a genuinely consumed original
-- ticket; even a matching active session and immutable intent cannot use it.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(sha256(convert_to('lifecycle-token-current-a1','UTF8')),
        sha256(convert_to('lifecycle-unverified-ticket','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),1,'remove-credential',decode('ee03','hex'))
    THEN RAISE EXCEPTION 'forged-proof donor ticket issue failed'; END IF;
END $$;
RESET ROLE;
INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at)
VALUES(sha256(convert_to('lifecycle-unverified-proof','UTF8')),sha256(convert_to('lifecycle-unverified-ticket','UTF8')),
    '00000000-0000-4000-8000-000000000e01',sha256(convert_to('lifecycle-token-current-a1','UTF8')),decode('ee01','hex'),
    statement_timestamp(),statement_timestamp()+interval '1 minute');
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-current-a1','UTF8')),
        sha256(convert_to('lifecycle-unverified-proof','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),decode('ee03','hex')))
    THEN RAISE EXCEPTION 'unconsumed original ticket accepted as proof'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-current-a1','UTF8')),
        sha256(convert_to('lifecycle-unused-proof','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),decode('ee03','hex'))
        WHERE revoked_sessions=0) THEN RAISE EXCEPTION 'unused credential removal did not report zero session revokes'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_remove_credential(sha256(convert_to('lifecycle-token-current-a1','UTF8')),
        sha256(convert_to('lifecycle-unused-proof','UTF8')),sha256(convert_to('lifecycle-binding','UTF8')),decode('ee03','hex')))
    THEN RAISE EXCEPTION 'consumed proof replayed'; END IF;
END $$;
RESET ROLE;

-- Remove the credential that is BOTH the proof credential and current
-- session credential, with another active key retained.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE bearer bytea:=sha256(convert_to('lifecycle-token-current-a1','UTF8'));
    ticket bytea:=sha256(convert_to('lifecycle-self-ticket','UTF8')); binding bytea:=sha256(convert_to('lifecycle-binding','UTF8'));
    proof bytea:=sha256(convert_to('lifecycle-self-proof','UTF8'));
BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'remove-credential',decode('ee01','hex')) THEN
        RAISE EXCEPTION 'self removal ticket issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',decode('ee01','hex'),
        decode('ee01','hex'),sha256(convert_to('lifecycle-handle-a','UTF8')),0,0,false,false,false,true,proof))
    THEN RAISE EXCEPTION 'self removal proof failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_remove_credential(bearer,proof,binding,decode('ee01','hex')) WHERE revoked_sessions=2)
    THEN RAISE EXCEPTION 'self removal failed exact active+expired associated revocation'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(bearer))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(sha256(convert_to('lifecycle-token-current-a2','UTF8'))))
    THEN RAISE EXCEPTION 'self removal revoked wrong current/remaining credential'; END IF;
END $$;
RESET ROLE;

-- Last active key must survive despite a valid exact fresh stepup proof.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE bearer bytea:=sha256(convert_to('lifecycle-token-current-a2','UTF8'));
    ticket bytea:=sha256(convert_to('lifecycle-last-ticket','UTF8')); binding bytea:=sha256(convert_to('lifecycle-binding','UTF8'));
    proof bytea:=sha256(convert_to('lifecycle-last-proof','UTF8'));
BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'remove-credential',decode('ee02','hex')) THEN
        RAISE EXCEPTION 'last removal donor issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'remove-credential',decode('ee02','hex'),
        decode('ee02','hex'),sha256(convert_to('lifecycle-handle-a','UTF8')),0,0,false,false,false,true,proof))
    THEN RAISE EXCEPTION 'last removal donor proof failed'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_remove_credential(bearer,proof,binding,decode('ee02','hex')))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(bearer))
    THEN RAISE EXCEPTION 'last active key removed or its session revoked'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='00000000-0000-4000-8000-000000000e01' AND revoked_at IS NULL)<>1
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_stepup_grants WHERE grant_hash=sha256(convert_to('lifecycle-last-proof','UTF8')) AND consumed_at IS NULL AND expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'last-key rejection consumed proof or altered credentials'; END IF;
END $$;

-- Revoke all production-only sessions, deliberately including current
-- bearer; remaining passkey remains active and legacy/foreign/dual untouched.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE bearer bytea:=sha256(convert_to('lifecycle-token-current-a2','UTF8'));
    ticket bytea:=sha256(convert_to('lifecycle-all-ticket','UTF8')); binding bytea:=sha256(convert_to('lifecycle-binding','UTF8'));
    proof bytea:=sha256(convert_to('lifecycle-all-proof','UTF8'));
BEGIN
    IF NOT genesis.prod_issue_stepup_challenge(bearer,ticket,binding,1,'revoke-all',NULL) THEN
        RAISE EXCEPTION 'revoke-all ticket issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_stepup(bearer,ticket,binding,1,'revoke-all',NULL,
        decode('ee02','hex'),sha256(convert_to('lifecycle-handle-a','UTF8')),0,0,false,false,false,true,proof))
    THEN RAISE EXCEPTION 'revoke-all proof failed'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_remove_credential(bearer,proof,binding,decode('ee02','hex')))
    THEN RAISE EXCEPTION 'revoke-all proof substituted for removal'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_revoke_all_sessions(bearer,proof,binding) WHERE revoked_sessions=2)
    THEN RAISE EXCEPTION 'revoke-all exact count failed'; END IF;
    IF EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(bearer))
       OR EXISTS(SELECT 1 FROM genesis.prod_revoke_all_sessions(bearer,proof,binding))
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(sha256(convert_to('lifecycle-token-foreign','UTF8'))))
    THEN RAISE EXCEPTION 'revoke-all wrong scope or replay'; END IF;
END $$;
RESET ROLE;

DO $$ BEGIN
    IF (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='00000000-0000-4000-8000-000000000e01' AND revoked_at IS NULL)<>1
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials WHERE credential_id=decode('ee02','hex') AND revoked_at IS NULL)
       OR (SELECT count(*) FROM genesis.prod_stepup_grants WHERE grant_hash IN (
           sha256(convert_to('lifecycle-unused-proof','UTF8')),sha256(convert_to('lifecycle-self-proof','UTF8')),
           sha256(convert_to('lifecycle-all-proof','UTF8'))) AND consumed_at IS NOT NULL)<>3
       OR (SELECT count(*) FROM genesis.prod_stepup_grants WHERE grant_hash IN (
           sha256(convert_to('lifecycle-unverified-proof','UTF8')),sha256(convert_to('lifecycle-last-proof','UTF8')),
           sha256(convert_to('lifecycle-expired-proof','UTF8')),sha256(convert_to('lifecycle-overlong-proof','UTF8'))) AND consumed_at IS NULL)<>4
       OR (SELECT sha256(convert_to(jsonb_agg(s ORDER BY token_hash)::text,'UTF8')) FROM genesis.auth_sessions s
          WHERE token_hash IN (sha256(convert_to('lifecycle-token-foreign','UTF8')),sha256(convert_to('lifecycle-token-ordinary','UTF8')),
          sha256(convert_to('lifecycle-token-alpha','UTF8')),sha256(convert_to('lifecycle-token-dual','UTF8'))))
          IS DISTINCT FROM (SELECT fingerprint FROM lifecycle_preserved_tokens)
       OR (SELECT sha256(convert_to(jsonb_agg(o ORDER BY owner_id,session_id)::text,'UTF8')) FROM genesis.originals o)
          IS DISTINCT FROM (SELECT fingerprint FROM lifecycle_original_baseline)
       OR genesis.authenticate_token(sha256(convert_to('lifecycle-token-ordinary','UTF8'))) IS NULL
       OR NOT EXISTS(SELECT 1 FROM genesis.alpha_authenticate_session(sha256(convert_to('lifecycle-token-alpha','UTF8'))))
    THEN RAISE EXCEPTION 'authority reduction altered protected originals, credentials, legacy or foreign state'; END IF;
END $$;
\echo PASS targeted removal and revoke-all: exact consumed proof/action/bearer/target/browser, unused target zero, deliberate self-revoke, last-key denial, correct active/expired token counts, no originals/legacy/dual/foreign changes

DO $$
DECLARE signature text; role_name text;
    roles text[]:=ARRAY['genesis_app','genesis_auth','genesis_alpha_auth','genesis_identity_maintenance','genesis_prod_storage_owner',
        'genesis_prod_identity_api','genesis_prod_context_api','genesis_prod_lookup','genesis_prod_revoker','genesis_prod_issuer',
        'genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer','genesis_prod_bearer_api','genesis_prod_entry_api'];
BEGIN
    FOREACH signature IN ARRAY ARRAY['genesis.prod_apply_stepup_revocation(bytea,bytea,bytea,text,bytea)',
        'genesis.prod_remove_credential(bytea,bytea,bytea,bytea)','genesis.prod_revoke_all_sessions(bytea,bytea,bytea)'] LOOP
        IF NOT EXISTS(SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
            WHERE p.oid=signature::regprocedure AND r.rolname='genesis_prod_lifecycle_revoker' AND p.prosecdef
            AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
           OR EXISTS(SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
             WHERE p.oid=signature::regprocedure AND a.grantee=0)
        THEN RAISE EXCEPTION 'lifecycle unsafe definer owner/search path/PUBLIC'; END IF;
        FOREACH role_name IN ARRAY roles LOOP
            IF has_function_privilege(role_name,signature,'EXECUTE')
                IS DISTINCT FROM (role_name='genesis_prod_lifecycle_revoker'
                    OR (role_name='genesis_prod_identity_api' AND signature NOT LIKE '%apply_stepup_revocation%'))
            THEN RAISE EXCEPTION 'lifecycle unexpected EXECUTE scope'; END IF;
        END LOOP;
    END LOOP;
END $$;
SET LOCAL ROLE genesis_prod_lifecycle_revoker;
DO $$ BEGIN
    BEGIN PERFORM genesis.prod_issue_session_for_verified_credential('00000000-0000-4000-8000-000000000e01',
            decode('ee02','hex'),sha256(convert_to('lifecycle-mint-denied','UTF8')));
        RAISE EXCEPTION 'lifecycle revoker invoked session minting helper';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM genesis.prod_issue_stepup_challenge(NULL,NULL,NULL,1,'revoke-all',NULL);
        RAISE EXCEPTION 'lifecycle revoker issued its own stepup proof';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN PERFORM original_utf8 FROM genesis.originals LIMIT 0;
        RAISE EXCEPTION 'lifecycle revoker manuscript read';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    BEGIN PERFORM genesis.prod_apply_stepup_revocation(NULL,NULL,NULL,'revoke-all',NULL);
        RAISE EXCEPTION 'identity API invoked private lifecycle helper';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id=decode('ee02','hex');
        RAISE EXCEPTION 'identity API directly revoked credential';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
\echo PASS authority reduction dedicated NOLOGIN definer, fixed action wrappers only, no mint/evidence issuance/raw manuscript access
ROLLBACK;
