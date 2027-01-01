-- Synthetic production session namespace assertions only.
-- Not a production login/runtime verification and never run against an installed service.
BEGIN;
DO $$
DECLARE
    valid_marker boolean;
BEGIN
    IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
        RAISE EXCEPTION 'production session namespace test requires loopback';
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
        RAISE EXCEPTION 'refusing non-lab production session namespace test';
    END IF;
    IF valid_marker IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'missing synthetic production session namespace marker';
    END IF;
END;
$$;

-- All digests are synthetic deterministic fixture values, never real bearer tokens.
INSERT INTO genesis.accounts(owner_id,state)
VALUES ('00000000-0000-4000-8000-000000000b01','active'),
       ('00000000-0000-4000-8000-000000000b02','active'),
       ('00000000-0000-4000-8000-000000000b03','deleting');
INSERT INTO genesis.accounts(owner_id)
SELECT '00000000-0000-4000-8000-000000000b04' WHERE NOT EXISTS (SELECT 1 FROM genesis.alpha_owner);
INSERT INTO genesis.alpha_owner(owner_id)
SELECT '00000000-0000-4000-8000-000000000b04' WHERE NOT EXISTS (SELECT 1 FROM genesis.alpha_owner);
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
SELECT owner_id,sha256(convert_to('namespace-handle-'||owner_id::text,'UTF8'))
FROM genesis.accounts WHERE owner_id IN ('00000000-0000-4000-8000-000000000b01',
    '00000000-0000-4000-8000-000000000b02','00000000-0000-4000-8000-000000000b03')
UNION ALL SELECT owner_id,sha256(convert_to('namespace-alpha-handle','UTF8')) FROM genesis.alpha_owner;
INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,
    backup_eligible,backup_state,created_at,revoked_at)
VALUES (decode('bb01','hex'),'00000000-0000-4000-8000-000000000b01',decode('abcd','hex'),-7,1,
    false,false,clock_timestamp()-interval '10 days',NULL),
       (decode('bb02','hex'),'00000000-0000-4000-8000-000000000b02',decode('abcd','hex'),-7,1,
    false,false,clock_timestamp()-interval '10 days',NULL),
       (decode('bb03','hex'),'00000000-0000-4000-8000-000000000b03',decode('abcd','hex'),-7,1,
    false,false,clock_timestamp()-interval '10 days',NULL),
       (decode('bb05','hex'),'00000000-0000-4000-8000-000000000b01',decode('abcd','hex'),-7,1,
    false,false,clock_timestamp()-interval '10 days',clock_timestamp());
INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,
    backup_eligible,backup_state,created_at)
SELECT decode('bb04','hex'),owner_id,decode('abcd','hex'),-7,1,false,false,
    clock_timestamp()-interval '10 days' FROM genesis.alpha_owner;
DO $$
DECLARE
    observed timestamptz := date_trunc('milliseconds',clock_timestamp());
    owner_a uuid := '00000000-0000-4000-8000-000000000b01';
    owner_b uuid := '00000000-0000-4000-8000-000000000b02';
    owner_c uuid := '00000000-0000-4000-8000-000000000b03';
    owner_alpha uuid;
    item record;
    digest bytea;
    created timestamptz;
BEGIN
    SELECT owner_id INTO STRICT owner_alpha FROM genesis.alpha_owner;
    FOR item IN SELECT * FROM (VALUES
        ('ordinary',owner_a,NULL::text), ('ordinary-logout',owner_a,NULL),
        ('alpha',owner_alpha,NULL), ('alpha-logout',owner_alpha,NULL),
        ('prod-a',owner_a,'bb01'), ('prod-b',owner_b,'bb02'),
        ('expired',owner_a,'bb01'), ('deadline',owner_a,'bb01'),
        ('revoked-session',owner_a,'bb01'), ('revoked-credential',owner_a,'bb05'),
        ('deleting',owner_c,'bb03'), ('dual-marker',owner_alpha,'bb04')
    ) AS fixtures(label,owner,credential)
    LOOP
        digest := sha256(convert_to('namespace-'||item.label,'UTF8'));
        created := CASE WHEN item.label IN ('expired','deadline') THEN observed-interval '8 days' ELSE observed END;
        INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at,revoked_at)
        VALUES(digest,item.owner,gen_random_uuid(),created,
            CASE WHEN item.label='expired' THEN observed-interval '1 hour' ELSE observed+interval '1 hour' END,
            created,CASE WHEN item.label='revoked-session' THEN observed ELSE NULL END);
        IF item.credential IS NOT NULL THEN
            INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id,authenticated_at)
            VALUES(digest,item.owner,decode(item.credential,'hex'),created);
        END IF;
        IF item.label IN ('alpha','alpha-logout','dual-marker') THEN
            INSERT INTO genesis.alpha_session_grants(token_hash) VALUES(digest);
        END IF;
    END LOOP;
END;
$$;

SET LOCAL ROLE genesis_auth;
DO $$
DECLARE label text; digest bytea;
BEGIN
    FOREACH label IN ARRAY ARRAY['ordinary','ordinary-logout','alpha','alpha-logout'] LOOP
        digest:=sha256(convert_to('namespace-'||label,'UTF8'));
        IF genesis.authenticate_token(digest) IS NULL
           OR NOT EXISTS (SELECT 1 FROM genesis.authenticate_session(digest)) THEN
            RAISE EXCEPTION 'legacy generic scalar/table authentication changed';
        END IF;
    END LOOP;
    FOREACH label IN ARRAY ARRAY['prod-a','prod-b','expired','deadline','revoked-session',
        'revoked-credential','deleting','dual-marker','unknown'] LOOP
        digest:=sha256(convert_to('namespace-'||label,'UTF8'));
        IF genesis.authenticate_token(digest) IS NOT NULL
           OR EXISTS (SELECT 1 FROM genesis.authenticate_session(digest))
           OR genesis.revoke_token(digest) THEN RAISE EXCEPTION 'ordinary namespace accepted production token: %',label; END IF;
    END LOOP;
    IF NOT genesis.revoke_token(sha256(convert_to('namespace-ordinary-logout','UTF8')))
    THEN RAISE EXCEPTION 'legacy ordinary revoke failed'; END IF;
    IF genesis.revoke_token(sha256(convert_to('namespace-ordinary-logout','UTF8')))
       OR genesis.authenticate_token(sha256(convert_to('namespace-ordinary-logout','UTF8'))) IS NOT NULL
    THEN RAISE EXCEPTION 'legacy ordinary revoke retry/lookup semantics changed'; END IF;
    BEGIN
        PERFORM genesis.prod_authenticate_session(sha256(convert_to('namespace-prod-a','UTF8')));
        RAISE EXCEPTION 'ordinary role invoked production lookup';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$$;
RESET ROLE;

SET LOCAL ROLE genesis_alpha_auth;
DO $$
DECLARE label text; digest bytea;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM genesis.alpha_authenticate_session(sha256(convert_to('namespace-alpha','UTF8'))))
    THEN RAISE EXCEPTION 'legacy genuine Alpha auth changed'; END IF;
    IF NOT genesis.alpha_revoke_session(sha256(convert_to('namespace-alpha-logout','UTF8')))
    THEN RAISE EXCEPTION 'legacy genuine Alpha revoke failed'; END IF;
    IF genesis.alpha_revoke_session(sha256(convert_to('namespace-alpha-logout','UTF8')))
    THEN RAISE EXCEPTION 'legacy genuine Alpha revoke retry changed'; END IF;
    FOREACH label IN ARRAY ARRAY['ordinary','prod-a','prod-b','dual-marker','unknown'] LOOP
        digest:=sha256(convert_to('namespace-'||label,'UTF8'));
        IF EXISTS (SELECT 1 FROM genesis.alpha_authenticate_session(digest))
           OR genesis.alpha_revoke_session(digest) THEN RAISE EXCEPTION 'Alpha accepted foreign namespace'; END IF;
    END LOOP;
END;
$$;
RESET ROLE;

SET LOCAL ROLE genesis_app;
DO $$
DECLARE label text;
BEGIN
    PERFORM set_config('app.owner_id','00000000-0000-4000-8000-000000000b01',true);
    IF NOT genesis.context_token_valid(sha256(convert_to('namespace-ordinary','UTF8')))
    THEN RAISE EXCEPTION 'ordinary transaction context changed'; END IF;
    FOREACH label IN ARRAY ARRAY['prod-a','prod-b','expired','deadline','revoked-session','revoked-credential','deleting','dual-marker'] LOOP
        IF genesis.context_token_valid(sha256(convert_to('namespace-'||label,'UTF8')))
        THEN RAISE EXCEPTION 'ordinary transaction context accepted production provenance'; END IF;
    END LOOP;
    BEGIN
        PERFORM genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8')));
        RAISE EXCEPTION 'ordinary app invoked production context';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM set_config('app.owner_id','',true);
END;
$$;
RESET ROLE;

SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE
    owner_a uuid := '00000000-0000-4000-8000-000000000b01';
    owner_b uuid := '00000000-0000-4000-8000-000000000b02';
    label text;
    digest bytea;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(sha256(convert_to('namespace-prod-a','UTF8')))
                   WHERE account_id=owner_a AND session_expires_at>clock_timestamp())
       OR NOT EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(sha256(convert_to('namespace-prod-b','UTF8')))
                   WHERE account_id=owner_b AND session_expires_at>clock_timestamp())
    THEN RAISE EXCEPTION 'valid production provenance not accepted'; END IF;
    FOREACH label IN ARRAY ARRAY['ordinary','alpha','expired','deadline','revoked-session','revoked-credential','deleting','dual-marker','unknown'] LOOP
        digest:=sha256(convert_to('namespace-'||label,'UTF8'));
        IF EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(digest))
        THEN RAISE EXCEPTION 'invalid production authentication: %',label; END IF;
    END LOOP;
    IF genesis.prod_revoke_session(owner_b,sha256(convert_to('namespace-prod-a','UTF8')))
       OR genesis.prod_revoke_session(owner_a,sha256(convert_to('namespace-ordinary','UTF8')))
       OR genesis.prod_revoke_session(owner_a,sha256(convert_to('namespace-alpha','UTF8')))
       OR genesis.prod_revoke_session(NULL,sha256(convert_to('namespace-prod-a','UTF8')))
       OR genesis.prod_revoke_session(owner_a,NULL)
    THEN RAISE EXCEPTION 'production revoke accepted foreign namespace or owner'; END IF;
    BEGIN
        PERFORM genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8')));
        RAISE EXCEPTION 'identity API invoked context-only capability';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$$;
SAVEPOINT revoke_rollback;
DO $$ BEGIN
    IF NOT genesis.prod_revoke_session('00000000-0000-4000-8000-000000000b01',sha256(convert_to('namespace-prod-a','UTF8')))
    THEN RAISE EXCEPTION 'production revoke failed inside transaction'; END IF;
    IF EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(sha256(convert_to('namespace-prod-a','UTF8'))))
    THEN RAISE EXCEPTION 'production revoke not effective inside transaction'; END IF;
END $$;
ROLLBACK TO SAVEPOINT revoke_rollback;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(sha256(convert_to('namespace-prod-a','UTF8'))))
    THEN RAISE EXCEPTION 'rolled-back revoke persisted'; END IF;
END $$;
RESET ROLE;

SET LOCAL ROLE genesis_prod_context_api;
DO $$
DECLARE label text;
BEGIN
    IF genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8'))) THEN
        RAISE EXCEPTION 'production context without owner accepted'; END IF;
    PERFORM set_config('app.owner_id','not-a-uuid',true);
    BEGIN
        PERFORM genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8')));
        RAISE EXCEPTION 'malformed owner context did not reject';
    EXCEPTION WHEN invalid_text_representation THEN NULL; END;
    PERFORM set_config('app.owner_id','',true);
    BEGIN
        PERFORM genesis.prod_authenticate_session(sha256(convert_to('namespace-prod-a','UTF8')));
        RAISE EXCEPTION 'context API invoked identity-only capability';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END;
$$;
SAVEPOINT owner_binding;
SET LOCAL app.owner_id='00000000-0000-4000-8000-000000000b01';
DO $$
DECLARE label text;
BEGIN
    IF NOT genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8'))) THEN
        RAISE EXCEPTION 'production context rejected its live owner'; END IF;
    FOREACH label IN ARRAY ARRAY['prod-b','ordinary','alpha','expired','deadline',
        'revoked-session','revoked-credential','deleting','dual-marker','unknown'] LOOP
        IF genesis.prod_context_token_valid(sha256(convert_to('namespace-'||label,'UTF8'))) THEN
            RAISE EXCEPTION 'production context crossed owner/namespace/credential boundary'; END IF;
    END LOOP;
END;
$$;
ROLLBACK TO SAVEPOINT owner_binding;
DO $$ BEGIN
    IF genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8')))
       OR nullif(current_setting('app.owner_id',true),'') IS NOT NULL THEN
        RAISE EXCEPTION 'transaction-local context survived rollback'; END IF;
END $$;
SET LOCAL app.owner_id='00000000-0000-4000-8000-000000000b02';
DO $$ BEGIN
    IF NOT genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-b','UTF8')))
       OR genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8'))) THEN
        RAISE EXCEPTION 'reused connection crossed owner boundary'; END IF;
END $$;
RESET ROLE;
SET LOCAL app.owner_id='';

-- Exercise both namespaces with the EXACT owner of the manually dual-marked
-- fixture; a wrong-owner false result must not masquerade as marker rejection.
DO $$
DECLARE owner_alpha uuid;
BEGIN
    SELECT owner_id INTO STRICT owner_alpha FROM genesis.alpha_owner;
    PERFORM set_config('app.owner_id',owner_alpha::text,true);
    SET LOCAL ROLE genesis_app;
    IF NOT genesis.context_token_valid(sha256(convert_to('namespace-alpha','UTF8')))
       OR genesis.context_token_valid(sha256(convert_to('namespace-dual-marker','UTF8')))
    THEN RAISE EXCEPTION 'generic context changed live Alpha or accepted dual marker'; END IF;
    RESET ROLE;
    SET LOCAL ROLE genesis_prod_context_api;
    IF genesis.prod_context_token_valid(sha256(convert_to('namespace-dual-marker','UTF8')))
       OR genesis.prod_context_token_valid(sha256(convert_to('namespace-alpha','UTF8')))
    THEN RAISE EXCEPTION 'same-owner production context accepted dual/Alpha marker'; END IF;
    RESET ROLE;
    SET LOCAL ROLE genesis_prod_identity_api;
    IF genesis.prod_revoke_session(owner_alpha,sha256(convert_to('namespace-dual-marker','UTF8')))
       OR genesis.prod_revoke_session(owner_alpha,sha256(convert_to('namespace-alpha','UTF8')))
    THEN RAISE EXCEPTION 'production revoke crossed ambiguous/Alpha marker'; END IF;
    RESET ROLE;
    PERFORM set_config('app.owner_id','',true);
END;
$$;

SET LOCAL ROLE genesis_prod_context_api;
SET LOCAL app.owner_id='00000000-0000-4000-8000-000000000b03';
DO $$ BEGIN
    IF genesis.prod_context_token_valid(sha256(convert_to('namespace-deleting','UTF8')))
    THEN RAISE EXCEPTION 'same-owner deleting account context accepted'; END IF;
END $$;
RESET ROLE;

-- An acquired context must be revalidated against live state, not only
-- issuance-time facts. Change the previously valid fixture, roll back, and
-- observe the same bearer recover within the disposable transaction.
SAVEPOINT credential_change;
UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id=decode('bb01','hex');
SET LOCAL ROLE genesis_prod_context_api;
SET LOCAL app.owner_id='00000000-0000-4000-8000-000000000b01';
DO $$ BEGIN
    IF genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8')))
    THEN RAISE EXCEPTION 'acquired context survived actual credential revocation'; END IF;
END $$;
RESET ROLE;
SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    IF EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(sha256(convert_to('namespace-prod-a','UTF8'))))
    THEN RAISE EXCEPTION 'lookup survived actual credential revocation'; END IF;
END $$;
RESET ROLE;
ROLLBACK TO SAVEPOINT credential_change;
SAVEPOINT account_change;
UPDATE genesis.accounts SET state='deleting' WHERE owner_id='00000000-0000-4000-8000-000000000b01';
SET LOCAL ROLE genesis_prod_context_api;
SET LOCAL app.owner_id='00000000-0000-4000-8000-000000000b01';
DO $$ BEGIN
    IF genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8')))
    THEN RAISE EXCEPTION 'acquired context survived actual account state change'; END IF;
END $$;
RESET ROLE;
ROLLBACK TO SAVEPOINT account_change;
SET LOCAL ROLE genesis_prod_context_api;
SET LOCAL app.owner_id='00000000-0000-4000-8000-000000000b01';
DO $$ BEGIN
    IF NOT genesis.prod_context_token_valid(sha256(convert_to('namespace-prod-a','UTF8')))
    THEN RAISE EXCEPTION 'context not restored after rolled-back state changes'; END IF;
END $$;
RESET ROLE;
SET LOCAL app.owner_id='';

SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE owner_a uuid := '00000000-0000-4000-8000-000000000b01';
BEGIN
    IF NOT genesis.prod_revoke_session(owner_a,sha256(convert_to('namespace-prod-a','UTF8')))
    THEN RAISE EXCEPTION 'production targeted revoke failed'; END IF;
    IF genesis.prod_revoke_session(owner_a,sha256(convert_to('namespace-prod-a','UTF8')))
       OR genesis.prod_revoke_session(owner_a,sha256(convert_to('namespace-revoked-session','UTF8')))
       OR NOT genesis.prod_revoke_session(owner_a,sha256(convert_to('namespace-expired','UTF8')))
       OR NOT genesis.prod_revoke_session(owner_a,sha256(convert_to('namespace-revoked-credential','UTF8')))
       OR NOT genesis.prod_revoke_session('00000000-0000-4000-8000-000000000b03',sha256(convert_to('namespace-deleting','UTF8')))
       OR NOT EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(sha256(convert_to('namespace-prod-b','UTF8'))))
    THEN RAISE EXCEPTION 'production targeted revoke lost namespace or reduction semantics'; END IF;
END;
$$;
RESET ROLE;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM genesis.auth_sessions WHERE token_hash=sha256(convert_to('namespace-dual-marker','UTF8')) AND revoked_at IS NULL)
       OR genesis.authenticate_token(sha256(convert_to('namespace-ordinary','UTF8'))) IS NULL
       OR NOT EXISTS (SELECT 1 FROM genesis.alpha_authenticate_session(sha256(convert_to('namespace-alpha','UTF8'))))
    THEN RAISE EXCEPTION 'production revocation changed unrelated existing token'; END IF;
END $$;
\echo PASS production namespace isolation: ordinary scalar/table/context/revoke, Alpha, production lookup/context/revoke; expiry, inactive account/credential, same-owner dual/Alpha marker, actual credential/account change, wrong owner, rollback/reuse and retained legacy tokens

DO $$
DECLARE
    signature text;
    role_name text;
    expected_owner text;
    expected_api text;
    scope_roles text[] := ARRAY['genesis_app','genesis_auth','genesis_alpha_auth','genesis_identity_maintenance',
        'genesis_prod_storage_owner','genesis_prod_issuer','genesis_prod_lookup','genesis_prod_revoker',
        'genesis_prod_identity_api','genesis_prod_context_api','genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer','genesis_prod_bearer_api','genesis_prod_entry_api'];
BEGIN
    FOREACH signature IN ARRAY ARRAY['genesis.prod_authenticate_session(bytea)',
        'genesis.prod_context_token_valid(bytea)','genesis.prod_revoke_session(uuid,bytea)'] LOOP
        expected_owner := CASE WHEN signature LIKE '%revoke%' THEN 'genesis_prod_revoker' ELSE 'genesis_prod_lookup' END;
        expected_api := CASE WHEN signature LIKE '%context%' THEN 'genesis_prod_context_api' ELSE 'genesis_prod_identity_api' END;
        IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
            WHERE p.oid=signature::regprocedure AND r.rolname=expected_owner AND p.prosecdef
            AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
           OR EXISTS (SELECT 1 FROM pg_proc p CROSS JOIN LATERAL
                aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
                WHERE p.oid=signature::regprocedure AND a.grantee=0)
        THEN RAISE EXCEPTION 'unsafe production namespace definer'; END IF;
        FOREACH role_name IN ARRAY scope_roles LOOP
            IF has_function_privilege(role_name,signature,'EXECUTE')
                IS DISTINCT FROM (role_name IN(expected_owner,expected_api)
                    OR (role_name IN ('genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer') AND signature='genesis.prod_authenticate_session(bytea)')
                    OR (role_name='genesis_prod_bearer_api' AND signature IN('genesis.prod_authenticate_session(bytea)','genesis.prod_revoke_session(uuid,bytea)')))
            THEN RAISE EXCEPTION 'unexpected namespace entrypoint authority: %, %',role_name,signature; END IF;
        END LOOP;
    END LOOP;
END;
$$;
SET LOCAL ROLE genesis_prod_revoker;
DO $$ BEGIN
    BEGIN
        UPDATE genesis.accounts SET sync_seq=73 WHERE owner_id='00000000-0000-4000-8000-000000000b01';
        RAISE EXCEPTION 'revocation definer account update unexpectedly succeeded';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
\echo PASS production namespace restricted execute ACL and fixed definer ownership; lock-only account permission denies write
DO $$ BEGIN
    IF NOT EXISTS(SELECT 1 FROM pg_proc p JOIN pg_roles r ON r.oid=p.proowner
        WHERE p.oid='genesis.alpha_context_token_valid(bytea)'::regprocedure
          AND r.rolname='genesis_alpha_issuer' AND p.prosecdef
          AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
       OR EXISTS(SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
        WHERE p.oid='genesis.alpha_context_token_valid(bytea)'::regprocedure AND a.grantee=0)
       OR NOT has_function_privilege('genesis_app','genesis.alpha_context_token_valid(bytea)','EXECUTE')
       OR has_function_privilege('genesis_auth','genesis.alpha_context_token_valid(bytea)','EXECUTE')
       OR has_function_privilege('genesis_prod_bearer_api','genesis.alpha_context_token_valid(bytea)','EXECUTE')
       OR has_function_privilege('genesis_prod_context_api','genesis.alpha_context_token_valid(bytea)','EXECUTE')
    THEN RAISE EXCEPTION 'unsafe exact Alpha checker ACL'; END IF;
END $$;
\echo PASS exact Alpha typed checker definer and narrow bearer capability ACL
ROLLBACK;
