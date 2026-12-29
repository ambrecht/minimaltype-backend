-- Disposable native-test fixture. NEVER apply to a real database.
-- Used only by the lab runner after fresh mktemp cluster creation.
CREATE TABLE public.lab_marker(marker text NOT NULL); INSERT INTO public.lab_marker VALUES ('GENESIS_SYNTHETIC_LAB_ONLY'); GRANT SELECT ON public.lab_marker TO genesis_app;
GRANT SELECT ON public.lab_marker TO genesis_auth;
CREATE FUNCTION genesis.lab_fail_receipt() RETURNS trigger LANGUAGE plpgsql AS $$BEGIN IF NEW.operation_id='11111111-1111-4111-8111-000000000999' THEN RAISE EXCEPTION 'synthetic rollback'; END IF; RETURN NEW; END$$;
CREATE TRIGGER lab_fail_receipt BEFORE INSERT ON genesis.operation_receipts FOR EACH ROW EXECUTE FUNCTION genesis.lab_fail_receipt();
-- Test-only deliberate statement delay. Transaction timeout must roll back
-- the original and sequence, rather than issuing an uncommitted receipt.
CREATE FUNCTION genesis.lab_delay_receipt() RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog, genesis, pg_temp AS $$
BEGIN
    IF NEW.operation_id = '11111111-1111-4111-8111-000000000998' THEN
        PERFORM pg_sleep(6);
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER lab_delay_receipt BEFORE INSERT ON genesis.operation_receipts
FOR EACH ROW EXECUTE FUNCTION genesis.lab_delay_receipt();
CREATE FUNCTION genesis.lab_fail_chunk() RETURNS trigger LANGUAGE plpgsql AS $$BEGIN IF NEW.session_id='00000000-0000-4000-8000-000000005100' AND EXISTS(SELECT 1 FROM genesis.search_jobs WHERE owner_id=NEW.owner_id AND session_id=NEW.session_id AND attempts=0) THEN RAISE EXCEPTION 'synthetic projection failure'; END IF; RETURN NEW; END$$;
CREATE TRIGGER lab_fail_chunk BEFORE INSERT ON genesis.search_chunks FOR EACH ROW EXECUTE FUNCTION genesis.lab_fail_chunk();
CREATE FUNCTION public.lab_reset() RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis SET client_min_messages=warning AS $$
BEGIN
 IF current_database()<>'mt_genesis_lab' OR NOT EXISTS(SELECT 1 FROM public.lab_marker WHERE marker='GENESIS_SYNTHETIC_LAB_ONLY') THEN RAISE EXCEPTION 'not disposable synthetic lab'; END IF;
 TRUNCATE genesis.accounts, genesis.login_challenges, genesis.login_rate_limits CASCADE;
 INSERT INTO genesis.accounts(owner_id,sync_seq) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed',1);
 INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200',1,now(),convert_to('retained after entitlement','UTF8'),26,1);
 INSERT INTO genesis.session_state(owner_id,session_id,revision) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200',1);
 INSERT INTO genesis.changes(owner_id,seq,kind,session_id,resource_revision) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed',1,'archived','00000000-0000-4000-8000-000000005200',1);
 INSERT INTO genesis.search_jobs(owner_id,session_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed','00000000-0000-4000-8000-000000005200');
 INSERT INTO genesis.accounts(owner_id) VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ee'),('fba009a3-bdc3-4675-8217-61c259bca6ef');
 INSERT INTO genesis.identities(issuer,subject,owner_id)
 VALUES ('legacy-test','writer@example.invalid','fba009a3-bdc3-4675-8217-61c259bca6ee');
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

-- Test-only expiry injection; never used by a hosted service.
CREATE FUNCTION public.lab_expire_login_challenge(challenge_digest bytea) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, genesis, pg_temp AS $$
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (
           SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY'
       ) THEN
        RAISE EXCEPTION 'not synthetic login lab';
    END IF;
    UPDATE genesis.login_challenges
    SET expires_at = clock_timestamp() - interval '1 second'
    WHERE challenge_hash = challenge_digest;
END;
$$;
REVOKE ALL ON FUNCTION public.lab_expire_login_challenge(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_expire_login_challenge(bytea) TO genesis_auth;

-- Narrow synthetic verifiers/fault injection, never applied in production.
CREATE FUNCTION public.lab_session_expiry(token_digest bytea, expected_owner uuid)
RETURNS timestamptz LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp AS $$
DECLARE expiry timestamptz;
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (
           SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY'
       ) THEN
        RAISE EXCEPTION 'not synthetic login lab';
    END IF;
    SELECT expires_at INTO expiry FROM genesis.auth_sessions
    WHERE token_hash = token_digest AND owner_id = expected_owner;
    RETURN expiry;
END;
$$;

CREATE FUNCTION public.lab_mark_account_deleting(expected_owner uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, genesis, pg_temp AS $$
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (
           SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY'
       ) THEN
        RAISE EXCEPTION 'not synthetic login lab';
    END IF;
    UPDATE genesis.accounts SET state = 'deleting' WHERE owner_id = expected_owner;
END;
$$;

CREATE FUNCTION public.lab_expire_login_rate_buckets() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, genesis, pg_temp AS $$
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (
           SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY'
       ) THEN
        RAISE EXCEPTION 'not synthetic login lab';
    END IF;
    UPDATE genesis.login_rate_limits SET window_started_at = clock_timestamp() - interval '16 minutes';
END;
$$;
REVOKE ALL ON FUNCTION public.lab_session_expiry(bytea,uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.lab_mark_account_deleting(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.lab_expire_login_rate_buckets() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_session_expiry(bytea,uuid) TO genesis_auth;
GRANT EXECUTE ON FUNCTION public.lab_mark_account_deleting(uuid) TO genesis_auth;
GRANT EXECUTE ON FUNCTION public.lab_expire_login_rate_buckets() TO genesis_auth;

-- Maintenance-specific guarded helpers, synthetic lab only. No account data
-- or test-only authority is included in the migration.
GRANT SELECT ON public.lab_marker TO genesis_identity_maintenance;
CREATE FUNCTION public.lab_seed_old_login_artifacts() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY') THEN
        RAISE EXCEPTION 'not disposable synthetic lab';
    END IF;
    INSERT INTO genesis.login_challenges (challenge_hash, verified_email_candidate, expires_at)
    SELECT sha256(convert_to('old-challenge-' || n::text, 'UTF8')),
           'expired@example.invalid', clock_timestamp() - interval '2 hours'
    FROM generate_series(1, 130) AS series(n);

    INSERT INTO genesis.login_rate_limits (key_kind, key_digest, window_started_at, request_count)
    SELECT 'caller', sha256(convert_to('old-rate-' || n::text, 'UTF8')),
           clock_timestamp() - interval '25 hours', 1
    FROM generate_series(1, 130) AS series(n);

    INSERT INTO genesis.login_challenges (challenge_hash, verified_email_candidate, expires_at)
    VALUES (
        sha256(convert_to('recently-expired', 'UTF8')),
        'recent@example.invalid', clock_timestamp() - interval '30 minutes'
    );
    INSERT INTO genesis.login_rate_limits (key_kind, key_digest, window_started_at, request_count)
    VALUES (
        'caller', sha256(convert_to('recently-expired-rate', 'UTF8')),
        clock_timestamp() - interval '23 hours', 1
    );
END;
$$;
REVOKE ALL ON FUNCTION public.lab_seed_old_login_artifacts() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_seed_old_login_artifacts() TO genesis_auth;
CREATE FUNCTION public.lab_lock_old_login_artifacts() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY') THEN
        RAISE EXCEPTION 'not disposable synthetic lab';
    END IF;
    PERFORM challenge_hash
    FROM genesis.login_challenges
    WHERE challenge_hash = sha256(convert_to('old-challenge-1', 'UTF8'))
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'missing synthetic challenge lock target'; END IF;
    PERFORM key_digest
    FROM genesis.login_rate_limits
    WHERE key_kind = 'caller' AND key_digest = sha256(convert_to('old-rate-1', 'UTF8'))
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'missing synthetic rate lock target'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.lab_lock_old_login_artifacts() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_lock_old_login_artifacts() TO genesis_auth;

-- Age one synthetic credential independently of the stored absolute expiry.
-- This verifies the server-side legacy ceiling and revalidation of an already
-- acquired context, without sleeping or reading real sessions.
CREATE FUNCTION public.lab_age_access_token(token_digest bytea) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
BEGIN
    IF current_database() <> 'mt_genesis_lab'
       OR NOT EXISTS (SELECT 1 FROM public.lab_marker WHERE marker = 'GENESIS_SYNTHETIC_LAB_ONLY') THEN
        RAISE EXCEPTION 'not disposable synthetic lab';
    END IF;
    UPDATE genesis.auth_sessions
    SET last_seen_at = clock_timestamp() - interval '169 hours'
    WHERE token_hash = token_digest;
    IF NOT FOUND THEN RAISE EXCEPTION 'missing synthetic credential'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.lab_age_access_token(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_age_access_token(bytea) TO genesis_auth;
