-- Disposable lab ONLY. Remove test login roles before restore evidence.
BEGIN;
DO $$ BEGIN
    IF current_database()<>'mt_genesis_lab' OR host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1'
       OR (SELECT count(*) FROM public.lab_marker WHERE marker='GENESIS_SYNTHETIC_LAB_ONLY')<>1
       OR (SELECT count(*) FROM public.prod_context_lab_marker WHERE marker='GENESIS_SYNTHETIC_TYPED_CONTEXT_ONLY')<>1
       OR (SELECT count(*) FROM public.genesis_migration_lab_marker WHERE marker='GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY')<>1
    THEN RAISE EXCEPTION 'not disposable typed context cleanup'; END IF;
END $$;
DROP TRIGGER IF EXISTS lab_prod_entry_http_fail_marker ON genesis.prod_session_grants;
DROP FUNCTION IF EXISTS public.prod_entry_http_lab_fail_marker();
DROP TRIGGER IF EXISTS lab_prod_entry_fail_marker ON genesis.prod_session_grants;
DROP FUNCTION IF EXISTS public.prod_entry_lab_fail_marker();
SELECT public.lab_reset();
DROP TABLE public.prod_context_lab_marker;
DROP ROLE mt_context_prod_bearer,mt_context_prod_app,mt_context_alpha_auth;
DROP ROLE IF EXISTS mt_context_prod_entry;
DO $$ BEGIN
    IF EXISTS(SELECT 1 FROM pg_roles WHERE rolname IN ('mt_context_prod_bearer','mt_context_prod_app','mt_context_alpha_auth','mt_context_prod_entry'))
       OR EXISTS(SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid OR r.oid=m.member
            WHERE r.rolname LIKE 'genesis_prod_%')
    THEN RAISE EXCEPTION 'typed context test membership leaked'; END IF;
END $$;
COMMIT;
\echo PASS typed namespace transient login roles removed; production NOLOGIN groups have zero members
