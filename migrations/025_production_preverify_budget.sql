-- Separate private pre-verification cost budget, no identity proof or public endpoint.
BEGIN;
ALTER TABLE genesis.prod_entry_rate_window ADD COLUMN lane text NOT NULL DEFAULT 'dispatch'
    CHECK(lane IN ('dispatch','preverify'));
ALTER TABLE genesis.prod_entry_rate_window DROP CONSTRAINT prod_entry_rate_window_pkey,
    ADD PRIMARY KEY(lane), ADD CHECK(lane<>'preverify' OR attempts<=300);
INSERT INTO genesis.prod_entry_rate_window(singleton,minute_bucket,attempts,lane) VALUES(true,-1,0,'preverify');
ALTER TABLE genesis.prod_entry_rate_subjects ADD COLUMN lane text NOT NULL DEFAULT 'dispatch'
    CHECK(lane IN ('dispatch','preverify'));
ALTER TABLE genesis.prod_entry_rate_subjects DROP CONSTRAINT prod_entry_rate_subjects_pkey,
    ADD PRIMARY KEY(lane,kind,key_digest),
    ADD CHECK(lane<>'preverify' OR (kind='binding' AND attempts<=12) OR (kind='credential' AND attempts<=24));

-- Existing dispatch cap and new pre-verification cap cannot consume or reset
-- one another. Only fixed wrappers are callable by scoped runtime.
CREATE FUNCTION genesis.prod_charge_entry_budget(
    budget_lane text,binding_key bytea,credential_key bytea,owner_key bytea,grant_key bytea
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    stored genesis.prod_entry_rate_window%ROWTYPE;
    observed bigint;
    subject record;
    maximum_attempts integer;
BEGIN
    IF budget_lane IS NULL OR budget_lane NOT IN ('dispatch','preverify')
       OR (budget_lane='preverify' AND (binding_key IS NULL OR credential_key IS NULL OR owner_key IS NOT NULL OR grant_key IS NOT NULL))
       OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
       OR EXISTS(SELECT 1 FROM unnest(ARRAY[binding_key,credential_key,owner_key,grant_key]) k
                 WHERE k IS NOT NULL AND octet_length(k)<>32)
    THEN RETURN false; END IF;
    maximum_attempts:=CASE budget_lane WHEN 'dispatch' THEN 600 ELSE 300 END;
    SELECT * INTO STRICT stored FROM genesis.prod_entry_rate_window WHERE lane=budget_lane FOR UPDATE;
    observed:=floor(extract(epoch FROM clock_timestamp())/60)::bigint;
    IF observed<stored.minute_bucket THEN
        -- Never reset a budget on wall-clock rollback.
        observed:=stored.minute_bucket;
    END IF;
    IF observed>stored.minute_bucket THEN
        -- Exclusive singleton lock bounds this deletion to at most 2400
        -- ephemeral counter rows, never sessions, manuscripts or audit data.
        DELETE FROM genesis.prod_entry_rate_subjects WHERE lane=budget_lane;
        UPDATE genesis.prod_entry_rate_window SET minute_bucket=observed,attempts=0 WHERE lane=budget_lane;
        stored.attempts:=0;
    END IF;
    IF stored.attempts>=maximum_attempts THEN RETURN false; END IF;
    UPDATE genesis.prod_entry_rate_window SET attempts=attempts+1 WHERE lane=budget_lane;
    FOR subject IN SELECT * FROM (VALUES
        ('binding',binding_key,CASE budget_lane WHEN 'dispatch' THEN 24 ELSE 12 END),
        ('credential',credential_key,CASE budget_lane WHEN 'dispatch' THEN 48 ELSE 24 END),
        ('owner',owner_key,100),('grant',grant_key,24)) AS keys(kind,digest,ceiling)
        WHERE digest IS NOT NULL
    LOOP
        IF EXISTS(SELECT 1 FROM genesis.prod_entry_rate_subjects counter
                  WHERE counter.lane=budget_lane AND counter.kind=subject.kind AND counter.key_digest=subject.digest
                    AND counter.attempts>=subject.ceiling)
        THEN RETURN false; END IF;
    END LOOP;
    INSERT INTO genesis.prod_entry_rate_subjects(lane,kind,key_digest,attempts)
    SELECT budget_lane,kind,digest,1 FROM (VALUES ('binding',binding_key),('credential',credential_key),
        ('owner',owner_key),('grant',grant_key)) AS keys(kind,digest) WHERE digest IS NOT NULL
    ON CONFLICT(lane,kind,key_digest) DO UPDATE SET attempts=prod_entry_rate_subjects.attempts+1;
    RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION genesis.prod_charge_entry_rate(
    binding_key bytea,credential_key bytea,owner_key bytea,grant_key bytea
) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT genesis.prod_charge_entry_budget('dispatch',binding_key,credential_key,owner_key,grant_key)
$$;
CREATE FUNCTION genesis.prod_charge_preverify_rate(binding_key bytea,credential_key bytea) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT genesis.prod_charge_entry_budget('preverify',binding_key,credential_key,NULL,NULL)
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_rate_owner;
ALTER FUNCTION genesis.prod_charge_entry_budget(text,bytea,bytea,bytea,bytea) OWNER TO genesis_prod_rate_owner;
ALTER FUNCTION genesis.prod_charge_preverify_rate(bytea,bytea) OWNER TO genesis_prod_rate_owner;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_rate_owner;
REVOKE ALL ON FUNCTION genesis.prod_charge_entry_budget(text,bytea,bytea,bytea,bytea),
    genesis.prod_charge_preverify_rate(bytea,bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_charge_preverify_rate(bytea,bytea) TO genesis_prod_entry_api;
COMMIT;
