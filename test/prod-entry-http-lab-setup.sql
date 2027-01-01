-- Isolated internal transport fixtures, no public server or real credentials.
BEGIN;
DO $$ BEGIN
  IF current_database()<>'mt_genesis_lab' OR host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1'
     OR (SELECT count(*) FROM public.lab_marker WHERE marker='GENESIS_SYNTHETIC_LAB_ONLY')<>1
     OR (SELECT count(*) FROM public.prod_context_lab_marker WHERE marker='GENESIS_SYNTHETIC_TYPED_CONTEXT_ONLY')<>1
     OR (SELECT count(*) FROM public.genesis_migration_lab_marker WHERE marker='GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY')<>1
     OR NOT EXISTS(SELECT 1 FROM pg_auth_members m JOIN pg_roles r ON r.oid=m.roleid JOIN pg_roles u ON u.oid=m.member
        WHERE u.rolname='mt_context_prod_entry' AND r.rolname='genesis_prod_entry_api'
          AND NOT m.admin_option AND m.inherit_option AND NOT m.set_option)
  THEN RAISE EXCEPTION 'not disposable typed entry HTTP fixture'; END IF;
END $$;
INSERT INTO genesis.accounts(owner_id) VALUES('00000000-0000-4000-8000-000000002201'),('00000000-0000-4000-8000-000000002202');
INSERT INTO genesis.prod_user_handles(owner_id,user_handle)
VALUES('00000000-0000-4000-8000-000000002201',decode(repeat('44',32),'hex')),
    ('00000000-0000-4000-8000-000000002202',decode(repeat('55',32),'hex'));
INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
VALUES('00000000-0000-4000-8000-000000002201',sha256(convert_to(repeat('L',64),'UTF8')),statement_timestamp(),statement_timestamp()+interval '10 minutes'),
    ('00000000-0000-4000-8000-000000002202',sha256(convert_to(repeat('M',64),'UTF8')),statement_timestamp(),statement_timestamp()+interval '10 minutes');
-- A committed response must never expose a partial grant or exception.
CREATE FUNCTION public.prod_entry_http_lab_fail_marker() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,genesis,pg_temp AS $$
BEGIN
  IF NEW.owner_id='00000000-0000-4000-8000-000000002202'
  THEN RAISE EXCEPTION 'synthetic HTTP marker rollback private diagnostic'; END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.prod_entry_http_lab_fail_marker() FROM PUBLIC;
CREATE TRIGGER lab_prod_entry_http_fail_marker BEFORE INSERT ON genesis.prod_session_grants
FOR EACH ROW EXECUTE FUNCTION public.prod_entry_http_lab_fail_marker();
COMMIT;
\echo PASS guarded isolated entry HTTP fixtures, no new role membership
