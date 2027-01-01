-- Isolated synthetic tenant fixtures only, using actual disabled 013/015
-- verified-result transitions. No signature/device/entropy claims.
BEGIN;
DO $$ BEGIN
    IF current_database()<>'mt_genesis_lab' OR host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1'
       OR (SELECT count(*) FROM public.lab_marker WHERE marker='GENESIS_SYNTHETIC_LAB_ONLY')<>1
       OR (SELECT count(*) FROM public.prod_context_lab_marker WHERE marker='GENESIS_SYNTHETIC_TYPED_CONTEXT_ONLY')<>1
       OR (SELECT count(*) FROM public.genesis_migration_lab_marker WHERE marker='GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY')<>1
    THEN RAISE EXCEPTION 'not disposable typed tenant lab'; END IF;
    IF (SELECT count(*) FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles u ON u.oid=m.member
        WHERE u.rolname IN ('mt_context_prod_bearer','mt_context_prod_app','mt_context_alpha_auth'))<>4
       OR (SELECT count(*) FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles u ON u.oid=m.member
           WHERE (u.rolname,r.rolname) IN (('mt_context_prod_bearer','genesis_prod_bearer_api'),
              ('mt_context_prod_app','genesis_app'),('mt_context_prod_app','genesis_prod_context_api'),
              ('mt_context_alpha_auth','genesis_alpha_auth'))
             AND NOT m.admin_option AND m.inherit_option AND NOT m.set_option)<>4
       OR (SELECT count(*) FROM pg_roles WHERE rolname IN ('mt_context_prod_bearer','mt_context_prod_app','mt_context_alpha_auth')
           AND rolcanlogin AND rolinherit AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls)<>3
    THEN RAISE EXCEPTION 'unexpected synthetic typed tenant role graph'; END IF;
END $$;
\echo PASS exact four transient typed tenant membership edges, no admin/SET ROLE options

INSERT INTO genesis.accounts(owner_id)
SELECT ('00000000-0000-4000-8000-'||lpad((200000+n)::text,12,'0'))::uuid FROM generate_series(1,100) n;
INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until)
SELECT ('00000000-0000-4000-8000-'||lpad((200000+n)::text,12,'0'))::uuid,'cloud_sync',statement_timestamp()+interval '1 day'
FROM generate_series(1,100) n;
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
SELECT ('00000000-0000-4000-8000-'||lpad((200000+n)::text,12,'0'))::uuid,
    sha256(convert_to('typed-tenant-020-handle-'||n,'UTF8')) FROM generate_series(1,100) n;
INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
SELECT ('00000000-0000-4000-8000-'||lpad((200000+n)::text,12,'0'))::uuid,
    sha256(convert_to('typed-tenant-020-grant-'||n,'UTF8')),statement_timestamp(),statement_timestamp()+interval '10 minutes'
FROM generate_series(1,100) n;

-- Real restricted role and transition, deterministic test-only canonical
-- bearer values are hashed before leaving the fixture. Never emit raw values.
SET LOCAL ROLE genesis_prod_identity_api;
DO $$
DECLARE n integer; owner uuid; grant_digest bytea; challenge bytea; binding bytea; expected_handle bytea; credential bytea;
BEGIN
  FOR n IN 1..100 LOOP
    owner:=('00000000-0000-4000-8000-'||lpad((200000+n)::text,12,'0'))::uuid;
    grant_digest:=sha256(convert_to('typed-tenant-020-grant-'||n,'UTF8'));
    challenge:=sha256(convert_to('typed-tenant-020-onboard-'||n,'UTF8'));
    binding:=sha256(convert_to('typed-tenant-020-bind-onboard-'||n,'UTF8'));
    expected_handle:=sha256(convert_to('typed-tenant-020-handle-'||n,'UTF8'));
    credential:=sha256(convert_to('typed-tenant-020-credential-'||n,'UTF8'));
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(grant_digest,challenge,binding,1) issued
                 WHERE issued.account_id=owner AND issued.user_handle=expected_handle)
       THEN RAISE EXCEPTION 'tenant onboarding issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(grant_digest,challenge,binding,1,expected_handle,
          credential,decode('abcd','hex'),-7,0,false,false,
          sha256(convert_to(encode(sha256(convert_to('typed-tenant-020-initial-'||n,'UTF8')),'hex'),'UTF8'))) completed
          WHERE completed.account_id=owner)
       THEN RAISE EXCEPTION 'tenant initial marker issuance failed'; END IF;
    challenge:=sha256(convert_to('typed-tenant-020-login-'||n,'UTF8'));
    binding:=sha256(convert_to('typed-tenant-020-bind-login-'||n,'UTF8'));
    IF NOT genesis.prod_issue_authentication_challenge(challenge,binding,1)
       THEN RAISE EXCEPTION 'tenant discoverable issue failed'; END IF;
    IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_authentication(challenge,binding,1,credential,expected_handle,
         0,0,false,false,false,sha256(convert_to(encode(sha256(convert_to('typed-tenant-020-discoverable-'||n,'UTF8')),'hex'),'UTF8'))) completed
         WHERE completed.account_id=owner)
       THEN RAISE EXCEPTION 'tenant discoverable marker issuance failed'; END IF;
  END LOOP;
END $$;
RESET ROLE;
DO $$ BEGIN
    IF (SELECT count(*) FROM genesis.prod_session_grants g JOIN genesis.accounts a USING(owner_id)
            WHERE a.owner_id BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100')<>200
       OR (SELECT count(DISTINCT g.token_hash) FROM genesis.prod_session_grants g
            WHERE g.owner_id BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100')<>200
       OR (SELECT count(*) FROM genesis.prod_credentials c
            WHERE c.owner_id BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100')<>100
       OR (SELECT count(*) FROM (SELECT g.owner_id FROM genesis.prod_session_grants g
            WHERE g.owner_id BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100'
            GROUP BY g.owner_id HAVING count(*)=2) owners)<>100
    THEN RAISE EXCEPTION 'production provenance fixture cardinality/uniqueness failed'; END IF;
END $$;
COMMIT;
\echo PASS 100 distinct synthetic production owners, 100 credentials, 200 distinct actual 013/015 hash-only provenances (no WebAuthn claim)
