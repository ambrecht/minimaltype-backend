-- Isolated, synthetic lab only; verifies the new function ownership and
-- direct-role boundaries both before and after fresh-cluster restore.
BEGIN;
DO $$
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (
           SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY'
       ) THEN
        RAISE EXCEPTION 'not synthetic login security lab';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_proc AS routine
        JOIN pg_roles AS owner_role ON owner_role.oid = routine.proowner
        WHERE routine.oid IN (
            'genesis.authenticate_token(bytea)'::regprocedure,
            'genesis.authenticate_session(bytea)'::regprocedure,
            'genesis.issue_login_challenge(bytea,text,bytea,bytea)'::regprocedure,
            'genesis.redeem_login_challenge(bytea,bytea)'::regprocedure
        )
          AND (
            owner_role.rolsuper OR owner_role.rolbypassrls OR owner_role.rolcanlogin
            OR owner_role.rolcreaterole OR owner_role.rolcreatedb OR owner_role.rolreplication
            OR owner_role.rolinherit OR NOT routine.prosecdef
            OR ('search_path=pg_catalog, genesis, pg_temp' = ANY(routine.proconfig))
                IS DISTINCT FROM true
            OR CASE
                WHEN routine.oid IN ('genesis.authenticate_token(bytea)'::regprocedure,
                                    'genesis.authenticate_session(bytea)'::regprocedure)
                THEN owner_role.rolname <> 'genesis_token_check'
                ELSE owner_role.rolname <> 'genesis_identity_issuer'
            END
          )
    ) THEN
        RAISE EXCEPTION 'unexpected login definer ownership or security flags';
    END IF;

    IF pg_has_role('mt_app', 'genesis_identity_issuer', 'MEMBER')
       OR pg_has_role('mt_auth', 'genesis_identity_issuer', 'MEMBER')
       OR has_schema_privilege('genesis_identity_issuer', 'genesis', 'CREATE') THEN
        RAISE EXCEPTION 'unexpected issuer role membership or CREATE privilege';
    END IF;

    IF has_table_privilege('mt_auth', 'genesis.auth_sessions', 'SELECT')
       OR has_table_privilege('mt_auth', 'genesis.auth_sessions', 'INSERT')
       OR has_column_privilege('mt_auth', 'genesis.auth_sessions', 'last_seen_at', 'UPDATE')
       OR has_table_privilege('mt_auth', 'genesis.login_challenges', 'SELECT')
       OR has_table_privilege('mt_auth', 'genesis.login_challenges', 'INSERT')
       OR has_column_privilege('mt_auth', 'genesis.login_challenges', 'used_at', 'UPDATE')
       OR has_table_privilege('mt_auth', 'genesis.login_rate_limits', 'SELECT') THEN
        RAISE EXCEPTION 'raw auth runtime authority unexpectedly retained';
    END IF;

    IF has_function_privilege('mt_app', 'genesis.authenticate_token(bytea)', 'EXECUTE')
       OR has_function_privilege('mt_app', 'genesis.authenticate_session(bytea)', 'EXECUTE')
       OR has_function_privilege(
           'mt_app', 'genesis.issue_login_challenge(bytea,text,bytea,bytea)', 'EXECUTE'
       )
       OR has_function_privilege('mt_app', 'genesis.redeem_login_challenge(bytea,bytea)', 'EXECUTE') THEN
        RAISE EXCEPTION 'manuscript role may not issue or authenticate tokens';
    END IF;

    IF NOT has_function_privilege('mt_auth', 'genesis.authenticate_token(bytea)', 'EXECUTE')
       OR NOT has_function_privilege('mt_auth', 'genesis.authenticate_session(bytea)', 'EXECUTE')
       OR NOT has_function_privilege(
           'mt_auth', 'genesis.issue_login_challenge(bytea,text,bytea,bytea)', 'EXECUTE'
       )
       OR NOT has_function_privilege(
           'mt_auth', 'genesis.redeem_login_challenge(bytea,bytea)', 'EXECUTE'
       ) THEN
        RAISE EXCEPTION 'auth entry-point permission missing';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_proc AS routine,
             aclexplode(coalesce(routine.proacl, acldefault('f', routine.proowner))) AS privilege
        WHERE routine.oid IN (
            'genesis.authenticate_token(bytea)'::regprocedure,
            'genesis.authenticate_session(bytea)'::regprocedure,
            'genesis.issue_login_challenge(bytea,text,bytea,bytea)'::regprocedure,
            'genesis.redeem_login_challenge(bytea,bytea)'::regprocedure
        )
          AND privilege.grantee = 0 AND privilege.privilege_type = 'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'PUBLIC execution privilege must be absent';
    END IF;
END;
$$;

-- Deadline helper has no raw credential access; runtime cannot use it as
-- a separate privileged entry point. Test an actual DST-crossing elapsed interval.
DO $$
BEGIN
    IF has_function_privilege('mt_auth', 'genesis.p0_session_deadline(timestamptz)', 'EXECUTE')
       OR has_function_privilege('mt_app', 'genesis.p0_session_deadline(timestamptz)', 'EXECUTE')
       OR NOT has_function_privilege('genesis_token_check', 'genesis.p0_session_deadline(timestamptz)', 'EXECUTE')
       OR NOT has_function_privilege('genesis_identity_issuer', 'genesis.p0_session_deadline(timestamptz)', 'EXECUTE') THEN
        RAISE EXCEPTION 'deadline helper grants are not isolated';
    END IF;
END;
$$;
SET LOCAL TIME ZONE 'America/New_York';
SET LOCAL ROLE genesis_token_check;
DO $$
BEGIN
    IF genesis.p0_session_deadline('2026-03-07T12:00:00Z') <> '2026-03-14T12:00:00Z'
       OR genesis.p0_session_deadline('2026-10-31T12:00:00Z') <> '2026-11-07T12:00:00Z' THEN
        RAISE EXCEPTION 'fixed elapsed deadline shifted during daylight saving';
    END IF;
END;
$$;
RESET ROLE;
SET LOCAL TIME ZONE 'UTC';

SET LOCAL ROLE genesis_identity_issuer;
DO $$
BEGIN
    BEGIN
        PERFORM original_utf8 FROM genesis.originals LIMIT 1;
        RAISE EXCEPTION 'issuer unexpectedly reads manuscripts';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM token_hash FROM genesis.auth_sessions LIMIT 1;
        RAISE EXCEPTION 'issuer unexpectedly reads session stores';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        UPDATE genesis.accounts SET sync_seq = 9999
        WHERE owner_id = 'fba009a3-bdc3-4675-8217-61c259bca6ee';
        RAISE EXCEPTION 'issuer unexpectedly changes account counter';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        UPDATE genesis.identities SET owner_id = 'fba009a3-bdc3-4675-8217-61c259bca6ef';
        RAISE EXCEPTION 'issuer unexpectedly changes existing ownership';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
ROLLBACK;
\echo PASS dedicated login definer ownership, restricted auth runtime and issuer no-manuscript/no-reassignment
