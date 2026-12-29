-- Disposable lab only. Invoked after the fixture, using the test cluster administrator.
-- These catalog and permission probes deliberately do not use private customer data.
BEGIN;

DO $$
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (
           SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY'
       ) THEN
        RAISE EXCEPTION 'security definer probe requires synthetic laboratory';
    END IF;
END;
$$;

DO $$
DECLARE
    unsafe_definers integer;
BEGIN
    SELECT count(*) INTO unsafe_definers
    FROM pg_proc AS routine
    JOIN pg_roles AS owner_role ON owner_role.oid = routine.proowner
    WHERE routine.oid IN (
        'genesis.context_token_valid(bytea)'::regprocedure,
        'genesis.revoke_token(bytea)'::regprocedure
    )
      AND (
          owner_role.rolsuper OR owner_role.rolbypassrls OR owner_role.rolcanlogin
          OR owner_role.rolcreaterole OR owner_role.rolcreatedb OR owner_role.rolreplication
          OR owner_role.rolinherit
          OR NOT routine.prosecdef
          OR ('search_path=pg_catalog, genesis, pg_temp' = ANY(routine.proconfig)) IS DISTINCT FROM true
          OR CASE
              WHEN routine.oid = 'genesis.context_token_valid(bytea)'::regprocedure
              THEN owner_role.rolname <> 'genesis_token_check'
              ELSE owner_role.rolname <> 'genesis_token_revoke'
             END
      );

    IF unsafe_definers <> 0 THEN
        RAISE EXCEPTION 'SECURITY DEFINER owner or search_path unsafe';
    END IF;

    IF pg_has_role('mt_app', 'genesis_token_check', 'MEMBER')
       OR pg_has_role('mt_app', 'genesis_token_revoke', 'MEMBER')
       OR pg_has_role('mt_auth', 'genesis_token_check', 'MEMBER')
       OR pg_has_role('mt_auth', 'genesis_token_revoke', 'MEMBER') THEN
        RAISE EXCEPTION 'runtime may not become definer';
    END IF;

    IF has_schema_privilege('genesis_token_check', 'genesis', 'CREATE')
       OR has_schema_privilege('genesis_token_revoke', 'genesis', 'CREATE') THEN
        RAISE EXCEPTION 'definer has unexpected CREATE';
    END IF;

    IF has_function_privilege('mt_app', 'genesis.revoke_token(bytea)', 'EXECUTE')
       OR has_function_privilege('mt_auth', 'genesis.context_token_valid(bytea)', 'EXECUTE') THEN
        RAISE EXCEPTION 'runtime entry-point separation violated';
    END IF;

    IF NOT has_function_privilege('mt_app', 'genesis.context_token_valid(bytea)', 'EXECUTE')
       OR NOT has_function_privilege('mt_auth', 'genesis.revoke_token(bytea)', 'EXECUTE') THEN
        RAISE EXCEPTION 'required runtime function permission missing';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_proc AS routine,
             aclexplode(coalesce(routine.proacl, acldefault('f', routine.proowner))) AS privilege
        WHERE routine.oid IN (
            'genesis.context_token_valid(bytea)'::regprocedure,
            'genesis.revoke_token(bytea)'::regprocedure
        )
          AND privilege.grantee = 0
          AND privilege.privilege_type = 'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'PUBLIC execution privilege must be absent';
    END IF;
END;
$$;

SET LOCAL ROLE genesis_token_check;
DO $$
BEGIN
    BEGIN
        PERFORM original_utf8 FROM genesis.originals LIMIT 1;
        RAISE EXCEPTION 'check role unexpectedly reads manuscripts';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        UPDATE genesis.auth_sessions SET revoked_at = clock_timestamp();
        RAISE EXCEPTION 'check role unexpectedly modifies tokens';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM family_id FROM genesis.auth_sessions LIMIT 1;
        RAISE EXCEPTION 'check role unexpectedly reads unrelated token fields';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;

SET LOCAL ROLE genesis_token_revoke;
DO $$
BEGIN
    -- Lock permission is genuinely usable on the synthetic row.
    PERFORM owner_id FROM genesis.accounts
    WHERE owner_id = 'fba009a3-bdc3-4675-8217-61c259bca6ee'
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'revoke role cannot acquire existing owner lock';
    END IF;

    -- The UPDATE column privilege exists to satisfy SELECT FOR UPDATE only.
    -- WITH CHECK(false) must make actual mutation impossible.
    BEGIN
        UPDATE genesis.accounts SET sync_seq = 9999
        WHERE owner_id = 'fba009a3-bdc3-4675-8217-61c259bca6ee';
        RAISE EXCEPTION 'revoke role unexpectedly updates account';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    BEGIN
        PERFORM original_utf8 FROM genesis.originals LIMIT 1;
        RAISE EXCEPTION 'revoke role unexpectedly reads manuscripts';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        UPDATE genesis.auth_sessions SET last_seen_at = clock_timestamp();
        RAISE EXCEPTION 'revoke role unexpectedly extends credential lifetime';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;

-- Role-exact runtime behavior: wrong owner never inherits token authority,
-- missing owner fails closed, and valid owner still rechecks the credential.
SET LOCAL ROLE genesis_app;
-- The caller can set a different search_path and create temporary shadow tables;
-- the definer must still read only the real schema-qualified auth_sessions.
CREATE TEMP TABLE auth_sessions (owner_id uuid, token_hash bytea);
INSERT INTO auth_sessions VALUES
    ('fba009a3-bdc3-4675-8217-61c259bca6ef', sha256(convert_to(repeat('A', 64), 'UTF8')));
SET LOCAL search_path = pg_temp, public;
DO $$
DECLARE
    token_hash bytea := sha256(convert_to(repeat('A', 64), 'UTF8'));
BEGIN
    PERFORM set_config('app.owner_id', '', true);
    IF genesis.context_token_valid(token_hash) THEN
        RAISE EXCEPTION 'missing owner accepted';
    END IF;
    PERFORM set_config('app.owner_id', 'fba009a3-bdc3-4675-8217-61c259bca6ef', true);
    IF genesis.context_token_valid(token_hash) THEN
        RAISE EXCEPTION 'foreign owner accepted';
    END IF;
    PERFORM set_config('app.owner_id', 'fba009a3-bdc3-4675-8217-61c259bca6ee', true);
    IF NOT genesis.context_token_valid(token_hash) THEN
        RAISE EXCEPTION 'valid owner credential denied';
    END IF;
END;
$$;
RESET ROLE;

-- Roll back any test transaction-local changes/locks before running Hspec.
ROLLBACK;
\echo PASS dedicated SECURITY DEFINER ownership, grants, RLS lock-only permission and runtime scope
