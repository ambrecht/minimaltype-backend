-- Disposable native-test fixture. NEVER apply to a real database.
-- Used only by the lab runner after fresh mktemp cluster creation.
CREATE TABLE public.lab_marker(marker text NOT NULL); INSERT INTO public.lab_marker VALUES ('GENESIS_SYNTHETIC_LAB_ONLY'); GRANT SELECT ON public.lab_marker TO genesis_app;
GRANT SELECT ON public.lab_marker TO genesis_auth;
CREATE FUNCTION genesis.lab_fail_receipt() RETURNS trigger LANGUAGE plpgsql AS $$BEGIN IF NEW.operation_id='11111111-1111-4111-8111-000000000999' THEN RAISE EXCEPTION 'synthetic rollback'; END IF; RETURN NEW; END$$;
CREATE TRIGGER lab_fail_receipt BEFORE INSERT ON genesis.operation_receipts FOR EACH ROW EXECUTE FUNCTION genesis.lab_fail_receipt();
CREATE FUNCTION genesis.lab_fail_chunk() RETURNS trigger LANGUAGE plpgsql AS $$BEGIN IF NEW.session_id='00000000-0000-4000-8000-000000005100' AND EXISTS(SELECT 1 FROM genesis.search_jobs WHERE owner_id=NEW.owner_id AND session_id=NEW.session_id AND attempts=0) THEN RAISE EXCEPTION 'synthetic projection failure'; END IF; RETURN NEW; END$$;
CREATE TRIGGER lab_fail_chunk BEFORE INSERT ON genesis.search_chunks FOR EACH ROW EXECUTE FUNCTION genesis.lab_fail_chunk();
CREATE FUNCTION public.lab_reset() RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis SET client_min_messages=warning AS $$
BEGIN
 IF current_database()<>'mt_genesis_lab' OR NOT EXISTS(SELECT 1 FROM public.lab_marker WHERE marker='GENESIS_SYNTHETIC_LAB_ONLY') THEN RAISE EXCEPTION 'not disposable synthetic lab'; END IF;
 TRUNCATE genesis.accounts CASCADE;
 INSERT INTO genesis.accounts(owner_id,sync_seq) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed',1);
 INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200',1,now(),convert_to('retained after entitlement','UTF8'),26,1);
 INSERT INTO genesis.session_state(owner_id,session_id,revision) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200',1);
 INSERT INTO genesis.changes(owner_id,seq,kind,session_id,resource_revision) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed',1,'archived','00000000-0000-4000-8000-000000005200',1);
 INSERT INTO genesis.search_jobs(owner_id,session_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200');
 INSERT INTO genesis.accounts(owner_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ee'),('fba009a3-bdc3-4675-8217-61c259bca6ef');
 INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until) SELECT owner_id,'cloud_sync',now()+interval '1 day' FROM genesis.accounts WHERE owner_id IN ('fba009a3-bdc3-4675-8217-61c259bca6ee','fba009a3-bdc3-4675-8217-61c259bca6ef');
 INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,expires_at,last_seen_at) SELECT sha256(convert_to(repeat(CASE WHEN owner_id='fba009a3-bdc3-4675-8217-61c259bca6ee' THEN 'A' ELSE 'B' END,64),'UTF8')),owner_id,gen_random_uuid(),now()+interval '1 day',now() FROM genesis.accounts WHERE owner_id IN ('fba009a3-bdc3-4675-8217-61c259bca6ee','fba009a3-bdc3-4675-8217-61c259bca6ef');
 INSERT INTO genesis.purged_sessions(owner_id,session_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ee','00000000-0000-4000-8000-000000000900');
 INSERT INTO genesis.purged_operations(owner_id,operation_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ee','11111111-1111-4111-8111-000000000901');
 INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,expires_at,last_seen_at) VALUES (sha256(convert_to(repeat('C',64),'UTF8')),'fba009a3-bdc3-4675-8217-61c259bca6ed',gen_random_uuid(),now()+interval '1 day',now());
 INSERT INTO genesis.accounts(owner_id,sync_seq) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ec',1);
 INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ec','cloud_sync',now()+interval '1 day');
 INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,expires_at,last_seen_at) VALUES (sha256(convert_to(repeat('D',64),'UTF8')),'fba009a3-bdc3-4675-8217-61c259bca6ec',gen_random_uuid(),now()+interval '1 day',now());
 INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ec','00000000-0000-4000-8000-000000005300',1,'2026-12-29T13:24:00.000Z',convert_to('retained reference','UTF8'),18,1);
 INSERT INTO genesis.session_state(owner_id,session_id,revision) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ec','00000000-0000-4000-8000-000000005300',1);
END $$;
REVOKE ALL ON FUNCTION public.lab_reset() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_reset() TO genesis_app;
SELECT public.lab_reset();
-- Test-only, guarded expiry helper; not part of product migrations.
CREATE FUNCTION public.lab_expire_soon(p_owner uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis AS $$
BEGIN
 IF current_database()<>'mt_genesis_lab' OR NOT EXISTS(SELECT 1 FROM public.lab_marker WHERE marker='GENESIS_SYNTHETIC_LAB_ONLY') OR p_owner<>'fba009a3-bdc3-4675-8217-61c259bca6ee' THEN RAISE EXCEPTION 'not disposable synthetic lab'; END IF;
 UPDATE genesis.entitlements SET valid_until=clock_timestamp()+interval '100 milliseconds' WHERE owner_id=p_owner AND entitlement='cloud_sync';
END $$;
REVOKE ALL ON FUNCTION public.lab_expire_soon(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_expire_soon(uuid) TO genesis_app;
