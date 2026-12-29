-- Only disposable lab/restore databases, never external state.
BEGIN;
DO $$
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (
           SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY'
       ) THEN
        RAISE EXCEPTION 'not synthetic identity maintenance lab';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_proc AS routine
        JOIN pg_roles AS owner_role ON owner_role.oid = routine.proowner
        WHERE routine.oid = 'genesis.prune_expired_login_artifacts()'::regprocedure
          AND owner_role.rolname = 'genesis_identity_cleanup'
          AND NOT owner_role.rolcanlogin AND NOT owner_role.rolsuper
          AND NOT owner_role.rolbypassrls AND NOT owner_role.rolinherit
          AND NOT owner_role.rolcreaterole AND NOT owner_role.rolcreatedb
          AND NOT owner_role.rolreplication
          AND routine.prosecdef
          AND 'search_path=pg_catalog, genesis, pg_temp' = ANY(routine.proconfig)
    ) THEN
        RAISE EXCEPTION 'unexpected maintenance definer privileges';
    END IF;

    IF pg_has_role('mt_identity_maintenance', 'genesis_identity_cleanup', 'MEMBER')
       OR pg_has_role('mt_auth', 'genesis_identity_maintenance', 'MEMBER')
       OR pg_has_role('mt_app', 'genesis_identity_maintenance', 'MEMBER')
       OR has_schema_privilege('genesis_identity_cleanup', 'genesis', 'CREATE')
       OR has_function_privilege(
           'mt_auth', 'genesis.prune_expired_login_artifacts()', 'EXECUTE'
       )
       OR has_function_privilege(
           'mt_app', 'genesis.prune_expired_login_artifacts()', 'EXECUTE'
       )
       OR NOT has_function_privilege(
           'mt_identity_maintenance', 'genesis.prune_expired_login_artifacts()', 'EXECUTE'
       ) THEN
        RAISE EXCEPTION 'maintenance capability is not isolated';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_proc AS routine,
             aclexplode(coalesce(routine.proacl, acldefault('f', routine.proowner))) AS privilege
        WHERE routine.oid = 'genesis.prune_expired_login_artifacts()'::regprocedure
          AND privilege.grantee = 0 AND privilege.privilege_type = 'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'PUBLIC cleanup permission must be absent';
    END IF;

    IF has_table_privilege('mt_identity_maintenance', 'genesis.login_challenges', 'DELETE')
       OR has_table_privilege('mt_identity_maintenance', 'genesis.login_rate_limits', 'DELETE')
       OR has_any_column_privilege('mt_identity_maintenance', 'genesis.login_challenges', 'SELECT')
       OR has_any_column_privilege('mt_identity_maintenance', 'genesis.login_rate_limits', 'SELECT')
       OR has_table_privilege('genesis_identity_cleanup', 'genesis.originals', 'DELETE')
       OR has_any_column_privilege('genesis_identity_cleanup', 'genesis.originals', 'SELECT')
       OR has_table_privilege('genesis_identity_cleanup', 'genesis.auth_sessions', 'DELETE')
       OR has_table_privilege('genesis_identity_cleanup', 'genesis.accounts', 'DELETE')
       OR has_table_privilege('genesis_identity_cleanup', 'genesis.identities', 'DELETE') THEN
        RAISE EXCEPTION 'raw or unrelated cleanup authority granted';
    END IF;
END;
$$;

-- Run the real capability after restore as well. The transaction is rolled
-- back so the probes cannot change the recovery fingerprints.
INSERT INTO genesis.login_challenges
    (challenge_hash, verified_email_candidate, expires_at)
VALUES (
    sha256(convert_to('maintenance-probe-challenge', 'UTF8')),
    'probe@example.invalid', clock_timestamp() - interval '2 hours'
);
INSERT INTO genesis.login_rate_limits
    (key_kind, key_digest, window_started_at, request_count)
VALUES (
    'caller', sha256(convert_to('maintenance-probe-key', 'UTF8')),
    clock_timestamp() - interval '25 hours', 1
);

SET LOCAL ROLE mt_identity_maintenance;
DO $$
DECLARE
    removed record;
BEGIN
    SELECT * INTO STRICT removed FROM genesis.prune_expired_login_artifacts();
    IF removed.deleted_challenges <> 1 OR removed.deleted_rate_keys <> 1 THEN
        RAISE EXCEPTION 'expected precisely one seeded old artifact of each kind';
    END IF;
    BEGIN
        DELETE FROM genesis.login_challenges;
        RAISE EXCEPTION 'maintenance caller can directly delete challenges';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM genesis.authenticate_token(sha256(convert_to('test', 'UTF8')));
        RAISE EXCEPTION 'maintenance caller can authenticate';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;

SET LOCAL ROLE genesis_identity_cleanup;
DO $$
BEGIN
    BEGIN
        DELETE FROM genesis.auth_sessions;
        RAISE EXCEPTION 'cleanup definer can delete access tokens';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        DELETE FROM genesis.originals;
        RAISE EXCEPTION 'cleanup definer can delete original text';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
ROLLBACK;
\echo PASS isolated bounded identity maintenance capability, no raw caller or manuscript authority
