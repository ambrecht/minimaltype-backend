-- Isolated verify of exact disabled 020 entry capability, no runtime member.
BEGIN;
DO $$
DECLARE
  allowed oid[] := ARRAY[
    'genesis.prod_issue_initial_onboarding_challenge(bytea,bytea,bytea,integer)'::regprocedure::oid,
    'genesis.prod_complete_verified_initial_onboarding(bytea,bytea,bytea,integer,bytea,bytea,bytea,integer,bigint,boolean,boolean,bytea)'::regprocedure::oid,
    'genesis.prod_issue_authentication_challenge(bytea,bytea,integer)'::regprocedure::oid,
    'genesis.prod_authentication_credential(bytea,bytea,integer,bytea,bytea)'::regprocedure::oid,
    'genesis.prod_complete_verified_authentication(bytea,bytea,integer,bytea,bytea,bigint,bigint,boolean,boolean,boolean,bytea)'::regprocedure::oid];
  proc record; relation record; col record;
BEGIN
  IF NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='genesis_prod_entry_api' AND NOT rolcanlogin AND NOT rolinherit
          AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls)
     OR EXISTS(SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid OR r.oid=m.member WHERE r.rolname='genesis_prod_entry_api')
     OR NOT has_schema_privilege('genesis_prod_entry_api','genesis','USAGE')
     OR has_schema_privilege('genesis_prod_entry_api','genesis','CREATE')
  THEN RAISE EXCEPTION 'invalid disabled production entry role'; END IF;
  FOR proc IN SELECT p.oid,p.proname,p.prosecdef,p.proconfig FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
           WHERE n.nspname='genesis' AND p.proname NOT LIKE 'lab\_%' ESCAPE '\'
  LOOP
    IF has_function_privilege('genesis_prod_entry_api',proc.oid,'EXECUTE') IS DISTINCT FROM (proc.oid=ANY(allowed))
      THEN RAISE EXCEPTION 'unexpected production entry function permission: %',proc.proname; END IF;
    IF proc.oid=ANY(allowed) AND (NOT proc.prosecdef OR (proc.proconfig @> ARRAY['search_path=pg_catalog, genesis, pg_temp']) IS DISTINCT FROM true)
      THEN RAISE EXCEPTION 'invalid entry definer'; END IF;
  END LOOP;
  FOR relation IN SELECT c.oid,c.relname FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
           WHERE n.nspname='genesis' AND c.relkind IN ('r','p','v','m','f')
  LOOP
    IF has_table_privilege('genesis_prod_entry_api',relation.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
      THEN RAISE EXCEPTION 'raw entry table right: %',relation.relname; END IF;
    FOR col IN SELECT attnum FROM pg_attribute WHERE attrelid=relation.oid AND attnum>0 AND NOT attisdropped LOOP
      IF has_column_privilege('genesis_prod_entry_api',relation.oid,col.attnum,'SELECT,INSERT,UPDATE,REFERENCES')
        THEN RAISE EXCEPTION 'raw entry column right: %',relation.relname; END IF;
    END LOOP;
  END LOOP;
END $$;
SET LOCAL ROLE genesis_prod_entry_api;
DO $$ BEGIN
  BEGIN
    PERFORM genesis.prod_authenticate_session(NULL);
    RAISE EXCEPTION 'entry accessed bearer lookup';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN
    PERFORM genesis.prod_context_token_valid(NULL);
    RAISE EXCEPTION 'entry accessed owner transaction checker';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN
    PERFORM genesis.prod_revoke_all_sessions(NULL,NULL,NULL);
    RAISE EXCEPTION 'entry accessed lifecycle';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN
    PERFORM original_utf8 FROM genesis.originals LIMIT 0;
    RAISE EXCEPTION 'entry accessed manuscripts';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
ROLLBACK;
\echo PASS disabled production entry role exact five functions, zero members, no raw columns/context/lifecycle/bearer rights
