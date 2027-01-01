-- Disabled production discoverable authentication, verified-result SQL only.
-- No HTTP, browser verifier, runtime role membership, recovery or self-service.
BEGIN;
CREATE INDEX prod_ceremonies_authentication_pending_idx ON genesis.prod_ceremonies(expires_at)
    WHERE purpose='authenticate' AND used_at IS NULL;

GRANT SELECT (owner_id,user_handle) ON genesis.prod_user_handles TO genesis_prod_lookup;
GRANT SELECT (public_key_cose,algorithm,sign_count,backup_eligible,backup_state)
    ON genesis.prod_credentials TO genesis_prod_lookup;
GRANT SELECT (challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at,used_at,attempt_count)
    ON genesis.prod_ceremonies TO genesis_prod_lookup;
GRANT SELECT (sign_count,backup_eligible,backup_state,revoked_at),
    UPDATE (sign_count,backup_state) ON genesis.prod_credentials TO genesis_prod_issuer;

-- A storage admission ceiling, NOT a source/identity/distributed rate limiter.
-- Two-integer advisory namespace is separate from historical bigint locks.
-- No owner lock is acquired here; finalization never acquires the quota lock.
CREATE FUNCTION genesis.prod_issue_authentication_challenge(
    challenge_digest bytea,binding_digest bytea,expected_policy_version integer
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    observed_at timestamptz;
    challenge_expiry timestamptz;
BEGIN
    IF challenge_digest IS NULL OR octet_length(challenge_digest)<>32
       OR binding_digest IS NULL OR octet_length(binding_digest)<>32
       OR expected_policy_version IS DISTINCT FROM 1
       -- A waiting repeatable-read snapshot can miss a newly admitted row.
       -- Fail closed unless the count sees the most recent committed state.
       OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
    THEN RETURN false; END IF;
    PERFORM pg_advisory_xact_lock(1718267891,15);
    observed_at := clock_timestamp();
    challenge_expiry := observed_at + interval '5 minutes';
    IF (SELECT count(*) FROM (
        SELECT 1 FROM genesis.prod_ceremonies
        WHERE purpose='authenticate' AND used_at IS NULL AND expires_at>observed_at
        LIMIT 100) AS active_tickets) >=100
    THEN RETURN false; END IF;
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)
        VALUES(challenge_digest,binding_digest,'authenticate',expected_policy_version,observed_at,challenge_expiry)
        ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RETURN false; END IF;
        IF challenge_expiry<=clock_timestamp() THEN
            RAISE EXCEPTION 'authentication challenge expired during insertion' USING ERRCODE='PZ001';
        END IF;
        RETURN true;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN RETURN false;
    END;
END;
$$;

-- After receiving a discoverable authenticator assertion, the TRUSTED
-- verifier obtains the exact credential metadata. The userHandle is not
-- standalone proof; the verifier must still check signature/RP/origin/UV.
-- No owner selector, list operation, token, or private manuscript data.
CREATE FUNCTION genesis.prod_authentication_credential(
    challenge_digest bytea,binding_digest bytea,expected_policy_version integer,
    presented_credential_id bytea,presented_user_handle bytea
) RETURNS TABLE (public_key_cose bytea,algorithm integer,sign_count bigint,
    backup_eligible boolean,backup_state boolean)
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT credential.public_key_cose,credential.algorithm,credential.sign_count,
           credential.backup_eligible,credential.backup_state
    FROM genesis.prod_credentials AS credential
    JOIN genesis.prod_user_handles AS handle ON handle.owner_id=credential.owner_id
    JOIN genesis.accounts AS account ON account.owner_id=credential.owner_id
    WHERE credential.credential_id=presented_credential_id
      AND handle.user_handle=presented_user_handle
      AND credential.revoked_at IS NULL AND account.state='active'
      AND expected_policy_version=1
      AND EXISTS (
          SELECT 1 FROM genesis.prod_ceremonies AS ticket
          WHERE ticket.challenge_hash=challenge_digest AND ticket.browser_binding_hash=binding_digest
            AND ticket.policy_version=expected_policy_version AND ticket.purpose='authenticate'
            AND ticket.issued_at<=clock_timestamp() AND ticket.expires_at>clock_timestamp()
            AND ticket.used_at IS NULL AND ticket.attempt_count<5)
$$;

-- Signature verification remains a separate trusted verifier's obligation.
-- The result carries exact prior signed-counter state and flags from the
-- lookup; userHandle/credential ownership is immutable and resolved here.
CREATE FUNCTION genesis.prod_complete_verified_authentication(
    challenge_digest bytea,binding_digest bytea,expected_policy_version integer,
    presented_credential_id bytea,presented_user_handle bytea,
    previous_counter bigint,new_counter bigint,
    presented_backup_eligible boolean,previous_backup_state boolean,new_backup_state boolean,
    session_digest bytea
) RETURNS TABLE (account_id uuid,session_expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    selected_owner uuid;
    ceremony record;
    stored_credential record;
    completed_grant record;
    observed_at timestamptz;
BEGIN
    IF challenge_digest IS NULL OR octet_length(challenge_digest)<>32
       OR binding_digest IS NULL OR octet_length(binding_digest)<>32
       OR expected_policy_version IS DISTINCT FROM 1
       OR presented_credential_id IS NULL OR octet_length(presented_credential_id) NOT BETWEEN 1 AND 1023
       OR presented_user_handle IS NULL OR octet_length(presented_user_handle)<>32
       OR previous_counter IS NULL OR previous_counter NOT BETWEEN 0 AND 4294967295
       OR new_counter IS NULL OR new_counter NOT BETWEEN 0 AND 4294967295
       OR NOT ((previous_counter=0 AND new_counter=0) OR new_counter>previous_counter)
       OR presented_backup_eligible IS NULL OR previous_backup_state IS NULL OR new_backup_state IS NULL
       OR ((previous_backup_state OR new_backup_state) AND NOT presented_backup_eligible)
       OR session_digest IS NULL OR octet_length(session_digest)<>32 THEN RETURN; END IF;

    SELECT credential.owner_id INTO selected_owner FROM genesis.prod_credentials AS credential
    WHERE credential.credential_id=presented_credential_id;
    IF NOT FOUND OR NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN; END IF;

    -- Owner then ticket then credential, never quota lock. Two owners can
    -- race the same anonymous ticket; PostgreSQL row lock serializes use.
    SELECT ticket.browser_binding_hash,ticket.purpose,ticket.policy_version,
           ticket.issued_at,ticket.expires_at,ticket.used_at,ticket.attempt_count
    INTO ceremony FROM genesis.prod_ceremonies AS ticket
    WHERE ticket.challenge_hash=challenge_digest FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT credential.sign_count,credential.backup_eligible,credential.backup_state,credential.revoked_at
    INTO stored_credential FROM genesis.prod_credentials AS credential
    WHERE credential.credential_id=presented_credential_id AND credential.owner_id=selected_owner
    FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    observed_at:=clock_timestamp();
    IF ceremony.purpose IS DISTINCT FROM 'authenticate'
       OR ceremony.browser_binding_hash IS DISTINCT FROM binding_digest
       OR ceremony.policy_version IS DISTINCT FROM expected_policy_version
       OR ceremony.issued_at>observed_at OR ceremony.expires_at<=observed_at
       OR ceremony.used_at IS NOT NULL OR ceremony.attempt_count>=5
       OR stored_credential.revoked_at IS NOT NULL
       OR stored_credential.sign_count IS DISTINCT FROM previous_counter
       OR stored_credential.backup_eligible IS DISTINCT FROM presented_backup_eligible
       OR stored_credential.backup_state IS DISTINCT FROM previous_backup_state
       OR NOT EXISTS (SELECT 1 FROM genesis.prod_user_handles AS handle
           WHERE handle.owner_id=selected_owner AND handle.user_handle=presented_user_handle)
    THEN RETURN; END IF;

    BEGIN
        -- Exact old counter+BS CAS, including legitimate 0/0 authenticators.
        UPDATE genesis.prod_credentials AS credential
        SET sign_count=new_counter,backup_state=new_backup_state
        WHERE credential.credential_id=presented_credential_id AND credential.owner_id=selected_owner
          AND credential.sign_count=previous_counter AND credential.backup_state=previous_backup_state
          AND credential.backup_eligible=presented_backup_eligible AND credential.revoked_at IS NULL;
        IF NOT FOUND THEN RETURN; END IF;
        IF ceremony.expires_at<=clock_timestamp() THEN
            RAISE EXCEPTION 'authentication expired during credential update' USING ERRCODE='PZ001';
        END IF;
        SELECT * INTO STRICT completed_grant FROM genesis.prod_issue_session_for_verified_credential(
            selected_owner,presented_credential_id,session_digest);
        observed_at:=clock_timestamp();
        IF ceremony.expires_at<=observed_at THEN
            RAISE EXCEPTION 'authentication expired during session insertion' USING ERRCODE='PZ001';
        END IF;
        -- Anonymous challenge stays ownerless, including after consumption.
        UPDATE genesis.prod_ceremonies AS ticket SET used_at=observed_at,attempt_count=attempt_count+1
        WHERE ticket.challenge_hash=challenge_digest AND ticket.purpose='authenticate'
          AND ticket.used_at IS NULL AND ticket.attempt_count<5;
        IF NOT FOUND THEN RAISE EXCEPTION 'authentication challenge changed during locked finalization'; END IF;
        RETURN QUERY SELECT completed_grant.account_id,completed_grant.session_expires_at;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN
        -- Roll back counter, BS, token, marker and consumption together.
        -- Unexpected token collision/storage error propagates, not replay.
        RETURN;
    END;
END;
$$;

GRANT CREATE ON SCHEMA genesis TO genesis_prod_lookup,genesis_prod_issuer;
ALTER FUNCTION genesis.prod_issue_authentication_challenge(bytea,bytea,integer) OWNER TO genesis_prod_issuer;
ALTER FUNCTION genesis.prod_authentication_credential(bytea,bytea,integer,bytea,bytea) OWNER TO genesis_prod_lookup;
ALTER FUNCTION genesis.prod_complete_verified_authentication(bytea,bytea,integer,bytea,bytea,bigint,bigint,boolean,boolean,boolean,bytea)
    OWNER TO genesis_prod_issuer;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_lookup,genesis_prod_issuer;
REVOKE ALL ON FUNCTION genesis.prod_issue_authentication_challenge(bytea,bytea,integer),
    genesis.prod_authentication_credential(bytea,bytea,integer,bytea,bytea),
    genesis.prod_complete_verified_authentication(bytea,bytea,integer,bytea,bytea,bigint,bigint,boolean,boolean,boolean,bytea)
    FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_issue_authentication_challenge(bytea,bytea,integer),
    genesis.prod_authentication_credential(bytea,bytea,integer,bytea,bytea),
    genesis.prod_complete_verified_authentication(bytea,bytea,integer,bytea,bytea,bigint,bigint,boolean,boolean,boolean,bytea)
    TO genesis_prod_identity_api;
COMMIT;
