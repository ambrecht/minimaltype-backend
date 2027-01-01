-- Disposable lab ONLY. Actual temporary restricted login membership used
-- by the separate native typed namespace test; no release/runtime role.
BEGIN;
DO $$ BEGIN
    IF current_database()<>'mt_genesis_lab' OR host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1'
       OR (SELECT count(*) FROM public.lab_marker WHERE marker='GENESIS_SYNTHETIC_LAB_ONLY')<>1
       OR (SELECT count(*) FROM public.genesis_migration_lab_marker WHERE marker='GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY')<>1
    THEN RAISE EXCEPTION 'not disposable typed context lab'; END IF;
    IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname IN ('mt_context_prod_bearer','mt_context_prod_app','mt_context_alpha_auth'))
    THEN RAISE EXCEPTION 'unexpected preexisting typed-context login'; END IF;
END $$;
SELECT public.lab_reset();
CREATE TABLE public.prod_context_lab_marker(marker text NOT NULL);
INSERT INTO public.prod_context_lab_marker VALUES('GENESIS_SYNTHETIC_TYPED_CONTEXT_ONLY');
CREATE ROLE mt_context_prod_bearer LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE mt_context_prod_app LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE mt_context_alpha_auth LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT genesis_prod_bearer_api TO mt_context_prod_bearer WITH INHERIT TRUE,SET FALSE;
GRANT genesis_app,genesis_prod_context_api TO mt_context_prod_app WITH INHERIT TRUE,SET FALSE;
GRANT genesis_alpha_auth TO mt_context_alpha_auth WITH INHERIT TRUE,SET FALSE;
GRANT SELECT ON public.prod_context_lab_marker TO mt_context_prod_bearer,mt_context_prod_app,mt_context_alpha_auth,mt_app,mt_auth;
INSERT INTO genesis.accounts(owner_id) VALUES('00000000-0000-4000-8000-000000001901'),
    ('00000000-0000-4000-8000-000000001902'),('00000000-0000-4000-8000-000000001903');
INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until)
SELECT owner_id,'cloud_sync',clock_timestamp()+interval '1 day' FROM genesis.accounts
WHERE owner_id IN ('00000000-0000-4000-8000-000000001901','00000000-0000-4000-8000-000000001902','00000000-0000-4000-8000-000000001903');
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
VALUES('00000000-0000-4000-8000-000000001901',sha256(convert_to('typed-p-handle','UTF8'))),
    ('00000000-0000-4000-8000-000000001902',sha256(convert_to('typed-q-handle','UTF8'))),
    ('00000000-0000-4000-8000-000000001903',sha256(convert_to('typed-alpha-malformed-handle','UTF8')));
INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
VALUES('00000000-0000-4000-8000-000000001901',sha256(convert_to('typed-p-grant','UTF8')),statement_timestamp(),statement_timestamp()+interval '10 minutes'),
    ('00000000-0000-4000-8000-000000001902',sha256(convert_to('typed-q-grant','UTF8')),statement_timestamp(),statement_timestamp()+interval '10 minutes');

-- Use actual disabled verified-result transition to mint test P/Q tokens.
-- Inert credential bytes are not a cryptographic proof.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE item record; grant_digest bytea; challenge bytea; binding bytea; expected_handle bytea;
BEGIN
    FOR item IN SELECT * FROM (VALUES
        ('p','00000000-0000-4000-8000-000000001901'::uuid,decode('1901','hex'),'P'),
        ('q','00000000-0000-4000-8000-000000001902'::uuid,decode('1902','hex'),'Q')
    ) AS fixtures(label,owner,credential,token_char)
    LOOP
        grant_digest:=sha256(convert_to('typed-'||item.label||'-grant','UTF8'));
        challenge:=sha256(convert_to('typed-'||item.label||'-onboard','UTF8'));
        binding:=sha256(convert_to('typed-'||item.label||'-binding','UTF8'));
        expected_handle:=sha256(convert_to('typed-'||item.label||'-handle','UTF8'));
        IF NOT EXISTS(SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(grant_digest,challenge,binding,1) AS issued
            WHERE issued.account_id=item.owner AND issued.user_handle=expected_handle)
        THEN RAISE EXCEPTION 'typed synthetic preauthorized onboarding failed'; END IF;
        IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(grant_digest,challenge,binding,1,expected_handle,
            item.credential,decode('abcd','hex'),-7,0,false,false,sha256(convert_to(repeat(item.token_char,64),'UTF8'))) AS completed
            WHERE completed.account_id=item.owner)
        THEN RAISE EXCEPTION 'typed synthetic production provenance issue failed'; END IF;
    END LOOP;
    IF NOT genesis.prod_issue_authentication_challenge(sha256(convert_to('typed-r-login','UTF8')),
        sha256(convert_to('typed-r-binding','UTF8')),1)
    THEN RAISE EXCEPTION 'typed synthetic discoverable issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_authentication(sha256(convert_to('typed-r-login','UTF8')),
        sha256(convert_to('typed-r-binding','UTF8')),1,decode('1901','hex'),sha256(convert_to('typed-p-handle','UTF8')),0,0,
        false,false,false,sha256(convert_to(repeat('R',64),'UTF8')))
        WHERE account_id='00000000-0000-4000-8000-000000001901')
    THEN RAISE EXCEPTION 'typed synthetic discoverable grant failed'; END IF;
END $$;
RESET ROLE;

-- Genuine historical-shaped legacy marker and explicitly malformed dual
-- marker are synthetic fixtures, no hosted owner account or runtime access.
INSERT INTO genesis.alpha_owner(owner_id) VALUES('00000000-0000-4000-8000-000000001903');
INSERT INTO genesis.alpha_credentials(owner_id,credential_id,public_key,counter,transports)
VALUES('00000000-0000-4000-8000-000000001903','dHlwZWQtYWxwaGEtY3JlZA','dHlwZWQtYWxwaGEta2V5',0,ARRAY['internal']);
INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
VALUES(decode('1903','hex'),'00000000-0000-4000-8000-000000001903',decode('abcd','hex'),-7,0,false,false);
INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at)
VALUES(sha256(convert_to(repeat('O',64),'UTF8')),'00000000-0000-4000-8000-000000001901',gen_random_uuid(),statement_timestamp(),statement_timestamp()+interval '1 hour',statement_timestamp()),
    (sha256(convert_to(repeat('H',64),'UTF8')),'00000000-0000-4000-8000-000000001903',gen_random_uuid(),statement_timestamp(),statement_timestamp()+interval '1 hour',statement_timestamp()),
    (sha256(convert_to(repeat('X',64),'UTF8')),'00000000-0000-4000-8000-000000001903',gen_random_uuid(),statement_timestamp(),statement_timestamp()+interval '1 hour',statement_timestamp()),
    (sha256(convert_to(repeat('K',64),'UTF8')),'00000000-0000-4000-8000-000000001903',gen_random_uuid(),statement_timestamp(),statement_timestamp()+interval '1 hour',statement_timestamp());
-- K is an independent live Alpha donor after the typed H marker removal.
INSERT INTO genesis.alpha_session_grants(token_hash) VALUES(sha256(convert_to(repeat('H',64),'UTF8'))),(sha256(convert_to(repeat('X',64),'UTF8'))),(sha256(convert_to(repeat('K',64),'UTF8')));
INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id,authenticated_at)
SELECT token_hash,owner_id,decode('1903','hex'),created_at FROM genesis.auth_sessions WHERE token_hash=sha256(convert_to(repeat('X',64),'UTF8'));
COMMIT;
