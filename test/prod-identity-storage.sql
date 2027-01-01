-- Synthetic production identity storage assertions only.
-- Not a WebAuthn/ceremony verifier and never run against an installed service.
BEGIN;
DO $$
DECLARE
    valid_marker boolean;
BEGIN
    IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
        RAISE EXCEPTION 'production identity storage test requires loopback';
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
        RAISE EXCEPTION 'refusing non-lab production identity storage test';
    END IF;
    IF valid_marker IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'missing synthetic production identity storage marker';
    END IF;
END;
$$;

DO $$
DECLARE
    owner_a uuid := gen_random_uuid();
    owner_b uuid := gen_random_uuid();
    owner_c uuid := gen_random_uuid();
    handle_a bytea := sha256(convert_to('synthetic-handle-a','UTF8'));
    handle_b bytea := sha256(convert_to('synthetic-handle-b','UTF8'));
    handle_c bytea := sha256(convert_to('synthetic-handle-c','UTF8'));
    cred_a bytea := decode('010203','hex');
    cred_a2 bytea := decode('010204','hex');
    cred_b bytea := decode('020304','hex');
    test_key bytea := decode('a1b2','hex'); -- inert bytes, not a verified COSE key
    token_a bytea := sha256(convert_to('synthetic-prod-marked-session-a','UTF8'));
    token_b bytea := sha256(convert_to('synthetic-prod-marked-session-b','UTF8'));
    ordinary_token bytea := sha256(convert_to('synthetic-unmarked-session','UTF8'));
    grant_c bytea := sha256(convert_to('synthetic-onboarding-c','UTF8'));
    challenge_a bytea := sha256(convert_to('synthetic-anonymous-challenge','UTF8'));
    binding_hash bytea := sha256(convert_to('synthetic-browser-binding','UTF8'));
    observed timestamptz := clock_timestamp();
BEGIN
    IF EXISTS (SELECT 1 FROM genesis.prod_user_handles)
       OR EXISTS (SELECT 1 FROM genesis.prod_credentials)
       OR EXISTS (SELECT 1 FROM genesis.prod_onboarding_grants)
       OR EXISTS (SELECT 1 FROM genesis.prod_session_grants)
       OR EXISTS (SELECT 1 FROM genesis.prod_ceremonies) THEN
        RAISE EXCEPTION 'disabled production identity lane unexpectedly populated';
    END IF;

    INSERT INTO genesis.accounts(owner_id) VALUES (owner_a), (owner_b), (owner_c);
    INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
        VALUES (owner_a,handle_a), (owner_b,handle_b);
    BEGIN
        INSERT INTO genesis.prod_user_handles VALUES (owner_c,handle_a);
        RAISE EXCEPTION 'duplicate WebAuthn user handle accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_user_handles VALUES (owner_c,decode('01','hex'));
        RAISE EXCEPTION 'short user handle accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    INSERT INTO genesis.prod_user_handles VALUES (owner_c,handle_c);
    BEGIN
        UPDATE genesis.prod_user_handles SET user_handle=handle_a || decode('00','hex') WHERE owner_id=owner_a;
        RAISE EXCEPTION 'user handle update accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    -- A valid-length, different unused handle must still be immutable.
    BEGIN
        UPDATE genesis.prod_user_handles SET user_handle=sha256(convert_to('changed-handle','UTF8')) WHERE owner_id=owner_a;
        RAISE EXCEPTION 'user handle reassignment accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE genesis.prod_user_handles SET owner_id=gen_random_uuid() WHERE owner_id=owner_a;
        RAISE EXCEPTION 'user handle owner reassignment accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
    VALUES (cred_a,owner_a,test_key,-7,0,true,true),
           (cred_a2,owner_a,test_key,-257,7,false,false),
           (cred_b,owner_b,test_key,-7,2,true,false);
    IF (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id=owner_a) <> 2 THEN
        RAISE EXCEPTION 'second independent credential not stored';
    END IF;
    BEGIN
        INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
            VALUES (cred_a,owner_b,test_key,-7,0,true,false);
        RAISE EXCEPTION 'global cross-owner credential ID collision accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
            VALUES (decode('04','hex'),owner_b,test_key,-7,0,false,true);
        RAISE EXCEPTION 'backup state without eligibility accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
            VALUES (decode('04','hex'),owner_b,test_key,-7,4294967296,true,true);
        RAISE EXCEPTION 'uint32 counter overflow accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
            VALUES (decode('04','hex'),gen_random_uuid(),test_key,-7,0,true,true);
        RAISE EXCEPTION 'credential without registered owner handle accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
            VALUES (decode(repeat('01',1024),'hex'),owner_a,test_key,-7,0,true,true);
        RAISE EXCEPTION 'oversized credential ID accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
            VALUES (decode('04','hex'),owner_b,test_key,-8,0,true,true);
        RAISE EXCEPTION 'unapproved COSE algorithm accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE genesis.prod_credentials SET owner_id=owner_b WHERE credential_id=cred_a;
        RAISE EXCEPTION 'credential owner reassignment accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE genesis.prod_credentials SET credential_id=decode('03','hex') WHERE credential_id=cred_a;
        RAISE EXCEPTION 'credential ID reassignment accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE genesis.prod_credentials SET public_key_cose=decode('ab','hex') WHERE credential_id=cred_a;
        RAISE EXCEPTION 'credential key overwrite accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE genesis.prod_credentials SET backup_eligible=false,backup_state=false WHERE credential_id=cred_a;
        RAISE EXCEPTION 'credential backup eligibility mutation accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE genesis.prod_credentials SET sign_count=1 WHERE credential_id=cred_a2;
        RAISE EXCEPTION 'credential counter regression accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    UPDATE genesis.prod_credentials SET sign_count=8 WHERE credential_id=cred_a2;
    UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id=cred_a2;
    BEGIN
        UPDATE genesis.prod_credentials SET revoked_at=NULL WHERE credential_id=cred_a2;
        RAISE EXCEPTION 'credential revocation reversed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;


    BEGIN
        UPDATE genesis.prod_credentials SET sign_count=9 WHERE credential_id=cred_a2;
        RAISE EXCEPTION 'revoked credential state changed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state,created_at)
            VALUES (decode('04','hex'),owner_b,test_key,-7,0,true,true,'infinity');
        RAISE EXCEPTION 'infinite credential creation timestamp accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at)
    VALUES (token_a,owner_a,gen_random_uuid(),observed,observed+interval '168 hours',observed),
           (token_b,owner_b,gen_random_uuid(),observed,observed+interval '168 hours',observed),
           (ordinary_token,owner_b,gen_random_uuid(),observed,observed+interval '168 hours',observed);
    INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id)
    VALUES (token_a,owner_a,cred_a);
    BEGIN
        INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id)
        VALUES (token_b,owner_a,cred_a);
        RAISE EXCEPTION 'production provenance matched wrong existing token owner';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id)
        VALUES (token_b,owner_b,cred_a);
        RAISE EXCEPTION 'production provenance associated foreign credential';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id)
    VALUES (token_b,owner_b,cred_b);
    BEGIN
        UPDATE genesis.prod_session_grants SET credential_id=cred_a2 WHERE token_hash=token_a;
        RAISE EXCEPTION 'existing production token provenance changed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    IF (SELECT count(DISTINCT session_ref) FROM genesis.prod_session_grants
        WHERE owner_id IN (owner_a,owner_b) AND octet_length(session_ref)=16)<>2 THEN
        RAISE EXCEPTION 'production session reference not independently allocated';
    END IF;
    BEGIN
        UPDATE genesis.prod_session_grants SET session_ref=uuid_send(gen_random_uuid()) WHERE token_hash=token_a;
        RAISE EXCEPTION 'existing production session reference changed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    IF EXISTS (SELECT 1 FROM genesis.prod_session_grants WHERE token_hash=ordinary_token) THEN
        RAISE EXCEPTION 'ordinary synthetic session automatically acquired production provenance';
    END IF;

    INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
    VALUES (owner_c,grant_c,observed,observed+interval '30 minutes');
    BEGIN
        INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
        VALUES (owner_b,sha256(convert_to('long-grant','UTF8')),observed,observed+interval '31 minutes');
        RAISE EXCEPTION 'onboarding grant lifetime cap bypassed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    BEGIN
        INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
        VALUES (owner_b,sha256(convert_to('infinite-grant','UTF8')),observed,'infinity');
        RAISE EXCEPTION 'infinite onboarding grant expiry accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)
    VALUES (challenge_a,binding_hash,'authenticate',1,observed,observed+interval '5 minutes');
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,issued_at,expires_at)
        VALUES (sha256(convert_to('bound-anonymous','UTF8')),binding_hash,'authenticate',1,owner_a,observed,observed+interval '1 minute');
        RAISE EXCEPTION 'anonymous authentication challenge accepted caller owner';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,onboarding_grant_hash,issued_at,expires_at)
    VALUES (sha256(convert_to('onboard-a','UTF8')),binding_hash,'register-onboard',1,owner_c,grant_c,observed,observed+interval '1 minute');
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,onboarding_grant_hash,issued_at,expires_at)
        VALUES (sha256(convert_to('onboard-foreign','UTF8')),binding_hash,'register-onboard',1,owner_b,grant_c,observed,observed+interval '1 minute');
        RAISE EXCEPTION 'foreign onboarding grant owner accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,stepup_action,issued_at,expires_at)
    VALUES (sha256(convert_to('stepup-a','UTF8')),binding_hash,'stepup',1,owner_a,token_a,'remove-credential',observed,observed+interval '1 minute'),
           (sha256(convert_to('add-a','UTF8')),binding_hash,'register-add',1,owner_a,token_a,'add-credential',observed,observed+interval '1 minute');
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,stepup_action,issued_at,expires_at)
        VALUES (sha256(convert_to('wrong-action','UTF8')),binding_hash,'register-add',1,owner_a,token_a,'delete-account',observed,observed+interval '1 minute');
        RAISE EXCEPTION 'wrong credential enrollment action accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,stepup_action,issued_at,expires_at)
        VALUES (sha256(convert_to('foreign-stepup','UTF8')),binding_hash,'stepup',1,owner_b,token_a,'export',observed,observed+interval '1 minute');
        RAISE EXCEPTION 'foreign production session stepup accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,stepup_action,issued_at,expires_at)
        VALUES (sha256(convert_to('ordinary-stepup','UTF8')),binding_hash,'stepup',1,owner_b,ordinary_token,'export',observed,observed+interval '1 minute');
        RAISE EXCEPTION 'unmarked ordinary session bound to production stepup';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)
        VALUES (sha256(convert_to('long-challenge','UTF8')),binding_hash,'authenticate',1,observed,observed+interval '6 minutes');
        RAISE EXCEPTION 'challenge lifetime cap bypassed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)
        VALUES (sha256(convert_to('bad-binding','UTF8')),decode('00','hex'),'authenticate',1,observed,observed+interval '1 minute');
        RAISE EXCEPTION 'short browser-binding digest accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)
        VALUES (challenge_a,binding_hash,'authenticate',1,observed,observed+interval '1 minute');
        RAISE EXCEPTION 'duplicate challenge digest accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)
        VALUES (sha256(convert_to('infinite-challenge','UTF8')),binding_hash,'authenticate',1,observed,'infinity');
        RAISE EXCEPTION 'infinite challenge expiry accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    UPDATE genesis.prod_ceremonies SET attempt_count=1,used_at=observed+interval '1 second' WHERE challenge_hash=challenge_a;
    BEGIN
        UPDATE genesis.prod_ceremonies SET used_at=NULL WHERE challenge_hash=challenge_a;
        RAISE EXCEPTION 'ceremony consumption reversed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE genesis.prod_ceremonies SET attempt_count=0 WHERE challenge_hash=challenge_a;
        RAISE EXCEPTION 'ceremony attempt count regressed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE genesis.prod_ceremonies SET browser_binding_hash=sha256(convert_to('changed-binding','UTF8')) WHERE challenge_hash=challenge_a;
        RAISE EXCEPTION 'ceremony browser binding reassigned';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        UPDATE genesis.prod_ceremonies SET attempt_count=2 WHERE challenge_hash=challenge_a;
        RAISE EXCEPTION 'consumed ceremony attempt count changed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    UPDATE genesis.prod_onboarding_grants SET consumed_at=observed+interval '1 second' WHERE owner_id=owner_c;
    BEGIN
        UPDATE genesis.prod_onboarding_grants SET consumed_at=NULL WHERE owner_id=owner_c;
        RAISE EXCEPTION 'onboarding consumption reversed';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    -- The new storage lane is not an implemented purge or recovery policy.
    BEGIN
        DELETE FROM genesis.accounts WHERE owner_id=owner_a;
        RAISE EXCEPTION 'account with production credential hard-deleted';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
    IF NOT EXISTS (SELECT 1 FROM genesis.prod_session_grants WHERE token_hash=token_a AND owner_id=owner_a AND credential_id=cred_a)
       OR NOT EXISTS (SELECT 1 FROM genesis.prod_credentials WHERE credential_id=cred_a AND owner_id=owner_a)
    THEN RAISE EXCEPTION 'rejected account deletion changed retained production metadata'; END IF;
END;
$$;
\echo PASS production identity storage: immutable owner/handle/key/BE/credential bindings; two credentials; one-way state; owner-bound session provenance and purpose-bound ceremony shape

DO $$
DECLARE
    role_name text;
    relation_name text;
    procedure_name text;
    column_name text;
    allowed_select text[];
    allowed_insert text[];
    allowed_update text[];
    roles text[] := ARRAY['genesis_prod_storage_owner','genesis_prod_identity_api','genesis_prod_lookup','genesis_prod_issuer','genesis_prod_context_api','genesis_prod_revoker','genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer','genesis_prod_bearer_api','genesis_prod_entry_api','genesis_prod_session_list_reader'];
    denied_roles text[] := ARRAY['genesis_app','genesis_auth','genesis_alpha_auth','genesis_identity_maintenance','genesis_prod_identity_api','genesis_prod_context_api','genesis_prod_bearer_api','genesis_prod_entry_api','genesis_prod_lifecycle_api'];
    relations text[] := ARRAY['prod_user_handles','prod_credentials','prod_onboarding_grants','prod_session_grants','prod_ceremonies'];
    procedures text[] := ARRAY['prod_preserve_handle_binding','prod_preserve_credential_binding','prod_preserve_onboarding_grant','prod_preserve_session_provenance','prod_preserve_ceremony_binding'];
BEGIN
    IF (SELECT count(*) FROM pg_roles WHERE rolname=ANY(roles) AND NOT
        (rolcanlogin OR rolinherit OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) <> cardinality(roles)
       OR EXISTS (SELECT 1 FROM pg_auth_members m
           JOIN pg_roles r ON r.oid=m.roleid OR r.oid=m.member WHERE r.rolname=ANY(roles)) THEN
        RAISE EXCEPTION 'unsafe or joined production identity roles';
    END IF;
    FOREACH role_name IN ARRAY roles LOOP
        IF has_schema_privilege(role_name,'genesis','CREATE')
           OR has_table_privilege(role_name,'genesis.originals','SELECT,INSERT,UPDATE,DELETE')
           OR has_table_privilege(role_name,'genesis.auth_sessions','SELECT,INSERT,UPDATE,DELETE') THEN
            RAISE EXCEPTION 'production identity storage role gained unrelated authority';
        END IF;
    END LOOP;
    FOREACH relation_name IN ARRAY relations LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
            JOIN pg_roles r ON r.oid=c.relowner WHERE n.nspname='genesis' AND c.relname=relation_name
                AND r.rolname='genesis_prod_storage_owner')
           OR EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
               CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
               WHERE n.nspname='genesis' AND c.relname=relation_name AND a.grantee=0) THEN
            RAISE EXCEPTION 'unsafe production identity table owner or PUBLIC permission';
        END IF;
        FOREACH role_name IN ARRAY denied_roles LOOP
            IF has_table_privilege(role_name,'genesis.'||relation_name,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
               OR has_any_column_privilege(role_name,'genesis.'||relation_name,'SELECT,INSERT,UPDATE,REFERENCES') THEN
                RAISE EXCEPTION 'production identity raw table privilege granted';
            END IF;
        END LOOP;
        -- Migration 014 grants exact marker-only legacy permissions and
        -- narrowly selected production lookup/revoke metadata; no runtime
        -- role receives raw rights. Keep every 013 issuer assertion below.
        FOREACH role_name IN ARRAY ARRAY['genesis_prod_lookup','genesis_prod_revoker','genesis_token_check','genesis_token_revoke'] LOOP
            allowed_select := CASE
                WHEN relation_name='prod_session_grants' AND role_name='genesis_prod_lookup'
                    THEN ARRAY['token_hash','owner_id','credential_id','session_ref']
                WHEN relation_name='prod_session_grants' AND role_name='genesis_prod_revoker'
                    THEN ARRAY['token_hash','owner_id']
                WHEN relation_name='prod_session_grants' AND role_name IN ('genesis_token_check','genesis_token_revoke')
                    THEN ARRAY['token_hash']
                WHEN relation_name='prod_credentials' AND role_name='genesis_prod_lookup'
                    THEN ARRAY['owner_id','credential_id','revoked_at','public_key_cose','algorithm','sign_count','backup_eligible','backup_state']
                WHEN relation_name='prod_user_handles' AND role_name='genesis_prod_lookup'
                    THEN ARRAY['owner_id','user_handle']
                WHEN relation_name='prod_ceremonies' AND role_name='genesis_prod_lookup'
                    THEN ARRAY['challenge_hash','browser_binding_hash','purpose','policy_version','issued_at','expires_at','used_at','attempt_count','owner_id','session_token_hash','stepup_action']
                ELSE ARRAY[]::text[] END;
            IF has_table_privilege(role_name,'genesis.'||relation_name,
                'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') THEN
                RAISE EXCEPTION 'namespace definer gained full table privilege';
            END IF;
            FOR column_name IN SELECT attname::text FROM pg_attribute
                WHERE attrelid=('genesis.'||relation_name)::regclass AND attnum>0 AND NOT attisdropped
            LOOP
                IF has_column_privilege(role_name,'genesis.'||relation_name,column_name,'SELECT')
                    IS DISTINCT FROM (column_name=ANY(allowed_select))
                   OR has_column_privilege(role_name,'genesis.'||relation_name,column_name,'INSERT,UPDATE,REFERENCES')
                THEN RAISE EXCEPTION 'unexpected namespace definer column privilege'; END IF;
            END LOOP;
        END LOOP;
        allowed_select := CASE relation_name
            WHEN 'prod_user_handles' THEN ARRAY['owner_id','user_handle']
            WHEN 'prod_credentials' THEN ARRAY['owner_id','credential_id','sign_count','backup_eligible','backup_state','revoked_at']
            WHEN 'prod_ceremonies' THEN ARRAY['challenge_hash','browser_binding_hash','purpose','policy_version','owner_id','session_token_hash',
                'stepup_action','issued_at','expires_at','used_at','attempt_count']
            ELSE ARRAY[]::text[] END;
        allowed_insert := CASE relation_name WHEN 'prod_ceremonies' THEN ARRAY['challenge_hash','browser_binding_hash','purpose','policy_version',
            'owner_id','session_token_hash','stepup_action','issued_at','expires_at'] ELSE ARRAY[]::text[] END;
        allowed_update := CASE relation_name WHEN 'prod_credentials' THEN ARRAY['sign_count','backup_state']
            WHEN 'prod_ceremonies' THEN ARRAY['used_at','attempt_count'] ELSE ARRAY[]::text[] END;
        IF has_table_privilege('genesis_prod_stepup_issuer','genesis.'||relation_name,
            'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') THEN
            RAISE EXCEPTION 'stepup issuer gained full existing table authority';
        END IF;
        FOR column_name IN SELECT attname::text FROM pg_attribute
            WHERE attrelid=('genesis.'||relation_name)::regclass AND attnum>0 AND NOT attisdropped
        LOOP
            IF has_column_privilege('genesis_prod_stepup_issuer','genesis.'||relation_name,column_name,'SELECT')
                    IS DISTINCT FROM (column_name=ANY(allowed_select))
               OR has_column_privilege('genesis_prod_stepup_issuer','genesis.'||relation_name,column_name,'INSERT')
                    IS DISTINCT FROM (column_name=ANY(allowed_insert))
               OR has_column_privilege('genesis_prod_stepup_issuer','genesis.'||relation_name,column_name,'UPDATE')
                    IS DISTINCT FROM (column_name=ANY(allowed_update))
               OR has_column_privilege('genesis_prod_stepup_issuer','genesis.'||relation_name,column_name,'REFERENCES')
            THEN RAISE EXCEPTION 'stepup issuer unexpected existing column right'; END IF;
        END LOOP;
        allowed_select := CASE relation_name
            WHEN 'prod_credentials' THEN ARRAY['owner_id','credential_id','revoked_at']
            WHEN 'prod_session_grants' THEN ARRAY['token_hash','owner_id','credential_id','session_ref']
            WHEN 'prod_ceremonies' THEN ARRAY['challenge_hash','purpose','policy_version','issued_at','expires_at','used_at','attempt_count']
            ELSE ARRAY[]::text[] END;
        allowed_update := CASE relation_name WHEN 'prod_credentials' THEN ARRAY['revoked_at'] ELSE ARRAY[]::text[] END;
        IF has_table_privilege('genesis_prod_lifecycle_revoker','genesis.'||relation_name,
            'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') THEN
            RAISE EXCEPTION 'lifecycle revoker gained full existing table authority';
        END IF;
        FOR column_name IN SELECT attname::text FROM pg_attribute
            WHERE attrelid=('genesis.'||relation_name)::regclass AND attnum>0 AND NOT attisdropped
        LOOP
            IF has_column_privilege('genesis_prod_lifecycle_revoker','genesis.'||relation_name,column_name,'SELECT')
                    IS DISTINCT FROM (column_name=ANY(allowed_select))
               OR has_column_privilege('genesis_prod_lifecycle_revoker','genesis.'||relation_name,column_name,'UPDATE')
                    IS DISTINCT FROM (column_name=ANY(allowed_update))
               OR has_column_privilege('genesis_prod_lifecycle_revoker','genesis.'||relation_name,column_name,'INSERT,REFERENCES')
            THEN RAISE EXCEPTION 'lifecycle revoker unexpected existing column right'; END IF;
        END LOOP;
        allowed_select := CASE relation_name
            WHEN 'prod_user_handles' THEN ARRAY['owner_id','user_handle']
            WHEN 'prod_credentials' THEN ARRAY['owner_id','credential_id','revoked_at']
            WHEN 'prod_ceremonies' THEN ARRAY['challenge_hash','owner_id','session_token_hash','purpose','policy_version','stepup_action',
                'browser_binding_hash','issued_at','expires_at','used_at','attempt_count']
            ELSE ARRAY[]::text[] END;
        allowed_insert := CASE relation_name
            WHEN 'prod_credentials' THEN ARRAY['owner_id','credential_id','public_key_cose','algorithm','sign_count','backup_eligible','backup_state','created_at']
            WHEN 'prod_ceremonies' THEN ARRAY['challenge_hash','owner_id','session_token_hash','purpose','policy_version','stepup_action',
                'browser_binding_hash','issued_at','expires_at'] ELSE ARRAY[]::text[] END;
        allowed_update := CASE relation_name WHEN 'prod_ceremonies' THEN ARRAY['used_at','attempt_count'] ELSE ARRAY[]::text[] END;
        IF has_table_privilege('genesis_prod_add_issuer','genesis.'||relation_name,
            'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') THEN
            RAISE EXCEPTION 'add issuer gained full existing table authority';
        END IF;
        FOR column_name IN SELECT attname::text FROM pg_attribute
            WHERE attrelid=('genesis.'||relation_name)::regclass AND attnum>0 AND NOT attisdropped
        LOOP
            IF has_column_privilege('genesis_prod_add_issuer','genesis.'||relation_name,column_name,'SELECT')
                    IS DISTINCT FROM (column_name=ANY(allowed_select))
               OR has_column_privilege('genesis_prod_add_issuer','genesis.'||relation_name,column_name,'INSERT')
                    IS DISTINCT FROM (column_name=ANY(allowed_insert))
               OR has_column_privilege('genesis_prod_add_issuer','genesis.'||relation_name,column_name,'UPDATE')
                    IS DISTINCT FROM (column_name=ANY(allowed_update))
               OR has_column_privilege('genesis_prod_add_issuer','genesis.'||relation_name,column_name,'REFERENCES')
            THEN RAISE EXCEPTION 'add issuer unexpected existing column right'; END IF;
        END LOOP;
        -- Migration 013 intentionally enables only the bounded initial
        -- onboarding definer's NOLOGIN issuer column permissions. Check
        -- the exact grant set rather than weaken migration012 ACL coverage.
        allowed_select := CASE relation_name
            WHEN 'prod_user_handles' THEN ARRAY['owner_id','user_handle']
            WHEN 'prod_credentials' THEN ARRAY['owner_id','credential_id','sign_count','backup_eligible','backup_state','revoked_at']
            WHEN 'prod_onboarding_grants' THEN ARRAY['owner_id','grant_hash','issued_at','expires_at','consumed_at']
            WHEN 'prod_ceremonies' THEN ARRAY['challenge_hash','browser_binding_hash','purpose','policy_version',
                'owner_id','onboarding_grant_hash','issued_at','expires_at','used_at','attempt_count']
            ELSE ARRAY[]::text[] END;
        allowed_insert := CASE relation_name
            WHEN 'prod_credentials' THEN ARRAY['owner_id','credential_id','public_key_cose','algorithm','sign_count','backup_eligible','backup_state','created_at']
            WHEN 'prod_session_grants' THEN ARRAY['token_hash','owner_id','credential_id','authenticated_at']
            WHEN 'prod_ceremonies' THEN ARRAY['challenge_hash','browser_binding_hash','purpose','policy_version',
                'owner_id','onboarding_grant_hash','issued_at','expires_at']
            ELSE ARRAY[]::text[] END;
        allowed_update := CASE relation_name
            WHEN 'prod_onboarding_grants' THEN ARRAY['consumed_at']
            WHEN 'prod_credentials' THEN ARRAY['sign_count','backup_state']
            WHEN 'prod_ceremonies' THEN ARRAY['used_at','attempt_count']
            ELSE ARRAY[]::text[] END;
        IF has_table_privilege('genesis_prod_issuer','genesis.'||relation_name,
            'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') THEN
            RAISE EXCEPTION 'production issuer gained full-table authority';
        END IF;
        FOR column_name IN SELECT attname::text FROM pg_attribute
            WHERE attrelid=('genesis.'||relation_name)::regclass AND attnum>0 AND NOT attisdropped
        LOOP
            IF has_column_privilege('genesis_prod_issuer','genesis.'||relation_name,column_name,'SELECT')
                   IS DISTINCT FROM (column_name=ANY(allowed_select))
               OR has_column_privilege('genesis_prod_issuer','genesis.'||relation_name,column_name,'INSERT')
                   IS DISTINCT FROM (column_name=ANY(allowed_insert))
               OR has_column_privilege('genesis_prod_issuer','genesis.'||relation_name,column_name,'UPDATE')
                   IS DISTINCT FROM (column_name=ANY(allowed_update))
               OR has_column_privilege('genesis_prod_issuer','genesis.'||relation_name,column_name,'REFERENCES') THEN
                RAISE EXCEPTION 'unexpected production issuer column permission: %.%',relation_name,column_name;
            END IF;
        END LOOP;
    END LOOP;
    FOR column_name IN SELECT attname::text FROM pg_attribute
        WHERE attrelid='genesis.auth_sessions'::regclass AND attnum>0 AND NOT attisdropped
    LOOP
        IF has_column_privilege('genesis_prod_issuer','genesis.auth_sessions',column_name,'INSERT')
                IS DISTINCT FROM (column_name=ANY(ARRAY['token_hash','owner_id','family_id','created_at','expires_at','last_seen_at']))
           OR has_column_privilege('genesis_prod_issuer','genesis.auth_sessions',column_name,'SELECT,UPDATE,REFERENCES') THEN
            RAISE EXCEPTION 'unexpected production issuer session column permission';
        END IF;
    END LOOP;
    FOR column_name IN SELECT attname::text FROM pg_attribute
        WHERE attrelid='genesis.accounts'::regclass AND attnum>0 AND NOT attisdropped
    LOOP
        IF has_column_privilege('genesis_prod_issuer','genesis.accounts',column_name,'SELECT')
                IS DISTINCT FROM (column_name=ANY(ARRAY['owner_id','state']))
           OR has_column_privilege('genesis_prod_issuer','genesis.accounts',column_name,'UPDATE')
                IS DISTINCT FROM (column_name='sync_seq')
           OR has_column_privilege('genesis_prod_issuer','genesis.accounts',column_name,'INSERT,REFERENCES') THEN
            RAISE EXCEPTION 'unexpected production issuer account-lock column permission';
        END IF;
    END LOOP;
    FOREACH role_name IN ARRAY ARRAY['genesis_prod_lookup','genesis_prod_revoker','genesis_prod_identity_api','genesis_prod_context_api','genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer','genesis_prod_bearer_api','genesis_prod_entry_api'] LOOP
        FOR column_name IN SELECT attname::text FROM pg_attribute
            WHERE attrelid='genesis.auth_sessions'::regclass AND attnum>0 AND NOT attisdropped
        LOOP
            allowed_select := CASE role_name
                WHEN 'genesis_prod_lookup' THEN ARRAY['token_hash','owner_id','revoked_at','expires_at','last_seen_at']
                WHEN 'genesis_prod_revoker' THEN ARRAY['token_hash','owner_id','revoked_at']
                WHEN 'genesis_prod_lifecycle_revoker' THEN ARRAY['token_hash','owner_id','revoked_at']
                ELSE ARRAY[]::text[] END;
            IF has_column_privilege(role_name,'genesis.auth_sessions',column_name,'SELECT') IS DISTINCT FROM (column_name=ANY(allowed_select))
               OR has_column_privilege(role_name,'genesis.auth_sessions',column_name,'UPDATE')
                    IS DISTINCT FROM (role_name IN ('genesis_prod_revoker','genesis_prod_lifecycle_revoker') AND column_name='revoked_at')
               OR has_column_privilege(role_name,'genesis.auth_sessions',column_name,'INSERT,REFERENCES') THEN
                RAISE EXCEPTION 'unexpected namespace session column privilege';
            END IF;
        END LOOP;
        FOR column_name IN SELECT attname::text FROM pg_attribute
            WHERE attrelid='genesis.accounts'::regclass AND attnum>0 AND NOT attisdropped
        LOOP
            allowed_select := CASE role_name WHEN 'genesis_prod_lookup' THEN ARRAY['owner_id','state']
                WHEN 'genesis_prod_revoker' THEN ARRAY['owner_id'] ELSE ARRAY[]::text[] END;
            IF has_column_privilege(role_name,'genesis.accounts',column_name,'SELECT') IS DISTINCT FROM (column_name=ANY(allowed_select))
               OR has_column_privilege(role_name,'genesis.accounts',column_name,'UPDATE')
                    IS DISTINCT FROM (role_name='genesis_prod_revoker' AND column_name='sync_seq')
               OR has_column_privilege(role_name,'genesis.accounts',column_name,'INSERT,REFERENCES') THEN
                RAISE EXCEPTION 'unexpected namespace account permission';
            END IF;
        END LOOP;
        IF has_column_privilege(role_name,'genesis.alpha_session_grants','token_hash','SELECT')
                IS DISTINCT FROM (role_name IN ('genesis_prod_lookup','genesis_prod_revoker','genesis_prod_lifecycle_revoker'))
           OR has_table_privilege(role_name,'genesis.alpha_session_grants','SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
           OR has_column_privilege(role_name,'genesis.alpha_session_grants','token_hash','INSERT,UPDATE,REFERENCES')
        THEN RAISE EXCEPTION 'unexpected Alpha marker permission'; END IF;
    END LOOP;
    FOREACH procedure_name IN ARRAY procedures LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
            JOIN pg_roles r ON r.oid=p.proowner WHERE n.nspname='genesis' AND p.proname=procedure_name
                AND r.rolname='genesis_prod_storage_owner' AND NOT p.prosecdef
                AND p.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp'])
           OR EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
               CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
               WHERE n.nspname='genesis' AND p.proname=procedure_name AND a.grantee=0) THEN
            RAISE EXCEPTION 'unsafe trigger owner/search path or PUBLIC permission';
        END IF;
        FOREACH role_name IN ARRAY (denied_roles||ARRAY['genesis_prod_issuer','genesis_prod_lookup','genesis_prod_revoker','genesis_prod_stepup_issuer','genesis_prod_lifecycle_revoker','genesis_prod_add_issuer']) LOOP
            IF has_function_privilege(role_name,'genesis.'||procedure_name||'()','EXECUTE') THEN
                RAISE EXCEPTION 'production identity trigger callable by runtime';
            END IF;
        END LOOP;
    END LOOP;
END;
$$;

SET LOCAL ROLE genesis_app;
DO $$ BEGIN
    BEGIN PERFORM user_handle FROM genesis.prod_user_handles LIMIT 0;
        RAISE EXCEPTION 'app role read production identity table';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;

SET LOCAL ROLE genesis_alpha_auth;
DO $$ BEGIN
    BEGIN PERFORM credential_id FROM genesis.prod_credentials LIMIT 0;
        RAISE EXCEPTION 'Alpha auth role read production credentials';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;

SET LOCAL ROLE genesis_prod_identity_api;
DO $$ BEGIN
    BEGIN PERFORM credential_id FROM genesis.prod_credentials LIMIT 0;
        RAISE EXCEPTION 'unwired production API role read raw credentials';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET LOCAL ROLE genesis_prod_issuer;
DO $$ BEGIN
    BEGIN PERFORM original_utf8 FROM genesis.originals LIMIT 0;
        RAISE EXCEPTION 'disabled production issuer read manuscripts';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
\echo PASS production identity storage: separate NOLOGIN roles/no membership, exact narrow issuer columns, fixed invoker triggers, PUBLIC/ordinary/Alpha/API raw rights denied
ROLLBACK;
