-- Private candidate budget, not network/source or production SLA acceptance.
BEGIN;
CREATE ROLE genesis_prod_rate_owner NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_rate_owner;
CREATE TABLE genesis.prod_entry_rate_window (
    singleton boolean PRIMARY KEY CHECK(singleton),
    minute_bucket bigint NOT NULL CHECK(minute_bucket>=-1),
    attempts integer NOT NULL CHECK(attempts BETWEEN 0 AND 600)
);
INSERT INTO genesis.prod_entry_rate_window VALUES(true,-1,0);
CREATE TABLE genesis.prod_entry_rate_subjects (
    kind text NOT NULL CHECK(kind IN ('binding','credential','owner','grant')),
    key_digest bytea NOT NULL CHECK(octet_length(key_digest)=32),
    attempts integer NOT NULL CHECK(attempts BETWEEN 1 AND 100),
    PRIMARY KEY(kind,key_digest)
);
ALTER TABLE genesis.prod_entry_rate_window OWNER TO genesis_prod_rate_owner;
ALTER TABLE genesis.prod_entry_rate_subjects OWNER TO genesis_prod_rate_owner;
REVOKE ALL ON genesis.prod_entry_rate_window,genesis.prod_entry_rate_subjects FROM PUBLIC;

-- All accepted canonical attempts consume the shared cap, including subject
-- refusals; invalid service keys/malformed bodies remain transport-bound.
-- At most four rows per charged attempt, no retained user records or raw IDs.
CREATE FUNCTION genesis.prod_charge_entry_rate(
    binding_key bytea,credential_key bytea,owner_key bytea,grant_key bytea
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    stored genesis.prod_entry_rate_window%ROWTYPE;
    observed bigint;
    subject record;
BEGIN
    IF current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
       OR EXISTS(SELECT 1 FROM unnest(ARRAY[binding_key,credential_key,owner_key,grant_key]) k
                 WHERE k IS NOT NULL AND octet_length(k)<>32)
    THEN RETURN false; END IF;
    SELECT * INTO STRICT stored FROM genesis.prod_entry_rate_window WHERE singleton FOR UPDATE;
    observed:=floor(extract(epoch FROM clock_timestamp())/60)::bigint;
    IF observed<stored.minute_bucket THEN
        -- Never reset a budget on wall-clock rollback.
        observed:=stored.minute_bucket;
    END IF;
    IF observed>stored.minute_bucket THEN
        -- Exclusive singleton lock bounds this deletion to at most 2400
        -- ephemeral counter rows, never sessions, manuscripts or audit data.
        DELETE FROM genesis.prod_entry_rate_subjects;
        UPDATE genesis.prod_entry_rate_window SET minute_bucket=observed,attempts=0 WHERE singleton;
        stored.attempts:=0;
    END IF;
    IF stored.attempts>=600 THEN RETURN false; END IF;
    UPDATE genesis.prod_entry_rate_window SET attempts=attempts+1 WHERE singleton;
    FOR subject IN SELECT * FROM (VALUES
        ('binding',binding_key,24),('credential',credential_key,48),
        ('owner',owner_key,100),('grant',grant_key,24)) AS keys(kind,digest,ceiling)
        WHERE digest IS NOT NULL
    LOOP
        IF EXISTS(SELECT 1 FROM genesis.prod_entry_rate_subjects counter
                  WHERE counter.kind=subject.kind AND counter.key_digest=subject.digest
                    AND counter.attempts>=subject.ceiling)
        THEN RETURN false; END IF;
    END LOOP;
    INSERT INTO genesis.prod_entry_rate_subjects(kind,key_digest,attempts)
    SELECT kind,digest,1 FROM (VALUES ('binding',binding_key),('credential',credential_key),
        ('owner',owner_key),('grant',grant_key)) AS keys(kind,digest) WHERE digest IS NOT NULL
    ON CONFLICT(kind,key_digest) DO UPDATE SET attempts=prod_entry_rate_subjects.attempts+1;
    RETURN true;
END;
$$;
GRANT EXECUTE ON FUNCTION genesis.prod_authenticate_session(bytea) TO genesis_prod_rate_owner;
-- Actual current authenticated owner only, never infer from a raw credential.
CREATE FUNCTION genesis.prod_rate_authenticated_owner(token_digest bytea) RETURNS uuid
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT account_id FROM genesis.prod_authenticate_session(token_digest)
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_rate_owner;
ALTER FUNCTION genesis.prod_charge_entry_rate(bytea,bytea,bytea,bytea) OWNER TO genesis_prod_rate_owner;
ALTER FUNCTION genesis.prod_rate_authenticated_owner(bytea) OWNER TO genesis_prod_rate_owner;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_rate_owner;
REVOKE ALL ON FUNCTION genesis.prod_charge_entry_rate(bytea,bytea,bytea,bytea),
    genesis.prod_rate_authenticated_owner(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_charge_entry_rate(bytea,bytea,bytea,bytea)
    TO genesis_prod_entry_api,genesis_prod_lifecycle_api;
GRANT EXECUTE ON FUNCTION genesis.prod_rate_authenticated_owner(bytea) TO genesis_prod_lifecycle_api;
COMMIT;
