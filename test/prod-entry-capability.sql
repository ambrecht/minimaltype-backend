-- Isolated verify of exact disabled 020 entry capability, no runtime member.
BEGIN;
DO $$
DECLARE valid_marker boolean;
BEGIN
  IF host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' THEN
    RAISE EXCEPTION 'production entry capability fixture requires loopback';
  END IF;
  IF current_database()='mt_genesis_lab' AND to_regclass('public.genesis_migration_lab_marker') IS NOT NULL THEN
    SELECT count(*)=1 INTO valid_marker FROM public.genesis_migration_lab_marker
      WHERE marker='GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY';
  ELSIF current_database()='mt_genesis_alpha' AND to_regclass('public.prod_identity_fresh_lab_marker') IS NOT NULL THEN
    SELECT count(*)=1 INTO valid_marker FROM public.prod_identity_fresh_lab_marker
      WHERE marker='GENESIS_SYNTHETIC_PROD_STORAGE_FRESH_LAB_ONLY';
  ELSE RAISE EXCEPTION 'refusing non-lab entry capability fixture'; END IF;
  IF valid_marker IS DISTINCT FROM true THEN RAISE EXCEPTION 'missing synthetic fixture marker'; END IF;
END $$;
DO $$
DECLARE
  allowed oid[] := ARRAY[
    'genesis.prod_issue_initial_onboarding_challenge(bytea,bytea,bytea,integer)'::regprocedure::oid,
    'genesis.prod_complete_verified_initial_onboarding(bytea,bytea,bytea,integer,bytea,bytea,bytea,integer,bigint,boolean,boolean,bytea)'::regprocedure::oid,
    'genesis.prod_issue_authentication_challenge(bytea,bytea,integer)'::regprocedure::oid,
    'genesis.prod_authentication_credential(bytea,bytea,integer,bytea,bytea)'::regprocedure::oid,
    'genesis.prod_complete_verified_authentication(bytea,bytea,integer,bytea,bytea,bigint,bigint,boolean,boolean,boolean,bytea)'::regprocedure::oid,
    'genesis.prod_charge_entry_rate(bytea,bytea,bytea,bytea)'::regprocedure::oid,
    'genesis.prod_charge_preverify_rate(bytea,bytea)'::regprocedure::oid];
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
    PERFORM genesis.prod_charge_entry_budget('preverify',NULL,NULL,NULL,NULL);
    RAISE EXCEPTION 'entry accessed generic private lane helper';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN
    PERFORM genesis.prod_rate_authenticated_owner(NULL);
    RAISE EXCEPTION 'anonymous entry accessed rate owner resolver';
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
-- Guarded synthetic test: a backward-clock observation must not reopen an
-- exhausted bucket. Expiring only dedicated rate counters is permitted.
UPDATE genesis.prod_entry_rate_window SET minute_bucket=floor(extract(epoch FROM clock_timestamp())/60)::bigint+2,attempts=600 WHERE lane='dispatch';
SET LOCAL ROLE genesis_prod_entry_api;
DO $$ BEGIN
 IF genesis.prod_charge_entry_rate(sha256(convert_to('synthetic-rate-rollback','UTF8')),NULL,NULL,NULL)
 THEN RAISE EXCEPTION 'clock rollback reopened global quota'; END IF;
 IF NOT genesis.prod_charge_preverify_rate(sha256(convert_to('preverify-binding','UTF8')),sha256(convert_to('preverify-credential','UTF8')))
 THEN RAISE EXCEPTION 'exhausted dispatch quota blocked preverification lane'; END IF;
END $$;
RESET ROLE;
UPDATE genesis.prod_entry_rate_window SET minute_bucket=floor(extract(epoch FROM clock_timestamp())/60)::bigint-2,attempts=600 WHERE lane='dispatch';
INSERT INTO genesis.prod_entry_rate_subjects(kind,key_digest,attempts)
VALUES('binding',sha256(convert_to('synthetic-expired-counter','UTF8')),24);
SET LOCAL ROLE genesis_prod_entry_api;
DO $$ BEGIN
 IF NOT genesis.prod_charge_entry_rate(sha256(convert_to('synthetic-new-counter','UTF8')),NULL,NULL,NULL)
 THEN RAISE EXCEPTION 'expired counter window not renewed'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT attempts FROM genesis.prod_entry_rate_window WHERE lane='dispatch')<>1
 OR (SELECT count(*) FROM genesis.prod_entry_rate_subjects WHERE lane='dispatch')<>1
 OR NOT EXISTS(SELECT 1 FROM genesis.prod_entry_rate_subjects WHERE lane='dispatch' AND kind='binding'
    AND key_digest=sha256(convert_to('synthetic-new-counter','UTF8')) AND attempts=1)
 THEN RAISE EXCEPTION 'counter reset retained old subjects or wrong count'; END IF;
 IF (SELECT attempts FROM genesis.prod_entry_rate_window WHERE lane='preverify')<>1
 OR (SELECT count(*) FROM genesis.prod_entry_rate_subjects WHERE lane='preverify')<>2
 THEN RAISE EXCEPTION 'dispatch reset changed preverification lane'; END IF;
END $$;
ROLLBACK;
\echo PASS disabled production entry role exact seven functions including separate bounded dispatch and preverification charge, zero members, no raw columns/context/lifecycle/bearer rights
