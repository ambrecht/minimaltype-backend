-- Disposable typed entry integration fixtures only. No actual WebAuthn.
BEGIN;
DO $$ BEGIN
  IF current_database()<>'mt_genesis_lab' OR host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1'
     OR (SELECT count(*) FROM public.lab_marker WHERE marker='GENESIS_SYNTHETIC_LAB_ONLY')<>1
     OR (SELECT count(*) FROM public.prod_context_lab_marker WHERE marker='GENESIS_SYNTHETIC_TYPED_CONTEXT_ONLY')<>1
     OR (SELECT count(*) FROM public.genesis_migration_lab_marker WHERE marker='GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY')<>1
     OR EXISTS(SELECT 1 FROM pg_roles WHERE rolname='mt_context_prod_entry')
  THEN RAISE EXCEPTION 'not disposable typed entry fixture'; END IF;
END $$;
CREATE ROLE mt_context_prod_entry LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT genesis_prod_entry_api TO mt_context_prod_entry WITH INHERIT TRUE,SET FALSE;
GRANT SELECT ON public.prod_context_lab_marker TO mt_context_prod_entry;
DO $$ BEGIN
  IF (SELECT count(*) FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member WHERE u.rolname='mt_context_prod_entry')<>1
     OR NOT EXISTS(SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles u ON u.oid=m.member
        WHERE u.rolname='mt_context_prod_entry' AND r.rolname='genesis_prod_entry_api'
          AND NOT m.admin_option AND m.inherit_option AND NOT m.set_option)
  THEN RAISE EXCEPTION 'unexpected synthetic entry role graph'; END IF;
END $$;
INSERT INTO genesis.accounts(owner_id) VALUES('00000000-0000-4000-8000-000000002101'),
    ('00000000-0000-4000-8000-000000002102'),('00000000-0000-4000-8000-000000002103');
INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until)
SELECT owner_id,'cloud_sync',statement_timestamp()+interval '1 day' FROM genesis.accounts
WHERE owner_id IN ('00000000-0000-4000-8000-000000002101','00000000-0000-4000-8000-000000002102','00000000-0000-4000-8000-000000002103');
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
VALUES('00000000-0000-4000-8000-000000002101',decode(repeat('11',32),'hex')),
    ('00000000-0000-4000-8000-000000002102',decode(repeat('22',32),'hex')),
    ('00000000-0000-4000-8000-000000002103',decode(repeat('33',32),'hex'));
INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
VALUES('00000000-0000-4000-8000-000000002101',sha256(convert_to(repeat('G',64),'UTF8')),statement_timestamp(),statement_timestamp()+interval '10 minutes'),
    ('00000000-0000-4000-8000-000000002102',sha256(convert_to(repeat('J',64),'UTF8')),statement_timestamp(),statement_timestamp()+interval '10 minutes'),
    ('00000000-0000-4000-8000-000000002103',sha256(convert_to(repeat('K',64),'UTF8')),statement_timestamp(),statement_timestamp()+interval '10 minutes');
-- Actual marker failure after token insertion must roll back all adapter
-- state. For one synthetic owner only; test drops/recreates this trigger.
CREATE FUNCTION public.prod_entry_lab_fail_marker() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,genesis,pg_temp AS $$
BEGIN
  IF current_setting('transaction_isolation')<>'read committed' THEN RAISE EXCEPTION 'synthetic entry requires RC'; END IF;
  IF NEW.owner_id='00000000-0000-4000-8000-000000002103'
  THEN RAISE EXCEPTION 'synthetic production marker rollback'; END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.prod_entry_lab_fail_marker() FROM PUBLIC;
CREATE TRIGGER lab_prod_entry_fail_marker BEFORE INSERT ON genesis.prod_session_grants
FOR EACH ROW EXECUTE FUNCTION public.prod_entry_lab_fail_marker();
COMMIT;
\echo PASS isolated production entry fixture, one narrow temporary role edge
