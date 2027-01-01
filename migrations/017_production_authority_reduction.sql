-- Disabled, exact step-up evidence consumption for authority reduction only.
-- No account deletion, credential enrollment, last-key override or recovery.
BEGIN;
CREATE ROLE genesis_prod_lifecycle_revoker
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_lifecycle_revoker;
GRANT EXECUTE ON FUNCTION genesis.prod_lock_active_owner(uuid),genesis.prod_authenticate_session(bytea)
    TO genesis_prod_lifecycle_revoker;
GRANT SELECT(token_hash,owner_id,revoked_at),UPDATE(revoked_at)
    ON genesis.auth_sessions TO genesis_prod_lifecycle_revoker;
GRANT SELECT(owner_id,credential_id,revoked_at),UPDATE(revoked_at)
    ON genesis.prod_credentials TO genesis_prod_lifecycle_revoker;
GRANT SELECT(token_hash,owner_id,credential_id) ON genesis.prod_session_grants TO genesis_prod_lifecycle_revoker;
GRANT SELECT(token_hash) ON genesis.alpha_session_grants TO genesis_prod_lifecycle_revoker;
GRANT SELECT(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at,consumed_at),
    UPDATE(consumed_at) ON genesis.prod_stepup_grants TO genesis_prod_lifecycle_revoker;
GRANT SELECT(challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash,target_credential_id)
    ON genesis.prod_stepup_intents TO genesis_prod_lifecycle_revoker;
GRANT SELECT(challenge_hash,purpose,policy_version,issued_at,expires_at,used_at,attempt_count)
    ON genesis.prod_ceremonies TO genesis_prod_lifecycle_revoker;

-- Private shared transition. The two exposed wrappers have fixed actions.
-- Ordinary and Alpha bearers, ambiguous markers, and all other owners' data
-- must remain outside the scope of any authority-reducing SQL mutation.
CREATE FUNCTION genesis.prod_apply_stepup_revocation(
    current_token_digest bytea,grant_digest bytea,binding_digest bytea,
    expected_action text,expected_target bytea
) RETURNS TABLE(revoked_sessions bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    current_session record;
    selected_owner uuid;
    current_credential bytea;
    session_deadline timestamptz;
    evidence record;
    observed_at timestamptz;
    affected bigint;
    changed bigint;
BEGIN
    IF current_token_digest IS NULL OR octet_length(current_token_digest)<>32
       OR grant_digest IS NULL OR octet_length(grant_digest)<>32
       OR binding_digest IS NULL OR octet_length(binding_digest)<>32
       OR expected_action IS NULL OR expected_action NOT IN ('remove-credential','revoke-all')
       OR ((expected_action='remove-credential')<>(expected_target IS NOT NULL))
       OR (expected_target IS NOT NULL AND octet_length(expected_target) NOT BETWEEN 1 AND 1023)
       -- Owner lock alone cannot refresh REPEATABLE READ's stale snapshot
       -- of other credential/session rows. Refuse non-RC before mutation.
       OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
    THEN RETURN; END IF;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND THEN RETURN; END IF;
    selected_owner:=current_session.account_id;
    IF NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN; END IF;

    -- Owner first, current token row then evidence and credential rows.
    -- The current token is still live while authorizing action, including
    -- deliberate self-revocation; future cleanup must respect this order.
    PERFORM 1 FROM genesis.auth_sessions AS session
    WHERE session.token_hash=current_token_digest AND session.owner_id=selected_owner
      AND session.revoked_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND OR current_session.account_id IS DISTINCT FROM selected_owner THEN RETURN; END IF;
    SELECT marker.credential_id INTO current_credential FROM genesis.prod_session_grants AS marker
    WHERE marker.token_hash=current_token_digest AND marker.owner_id=selected_owner;
    IF NOT FOUND THEN RETURN; END IF;

    SELECT proof.issued_at AS proof_issued,proof.expires_at AS proof_expiry,
           proof.consumed_at,proof.verified_credential_id,
           ticket.issued_at AS ticket_issued,ticket.expires_at AS ticket_expiry,
           ticket.used_at AS ticket_used,ticket.attempt_count AS ticket_attempts
    INTO evidence
    FROM genesis.prod_stepup_grants AS proof
    JOIN genesis.prod_stepup_intents AS intent
      ON intent.challenge_hash=proof.challenge_hash AND intent.owner_id=proof.owner_id
      AND intent.session_token_hash=proof.session_token_hash
    JOIN genesis.prod_ceremonies AS ticket ON ticket.challenge_hash=intent.challenge_hash
    WHERE proof.grant_hash=grant_digest AND proof.owner_id=selected_owner
      AND proof.session_token_hash=current_token_digest AND intent.purpose='stepup'
      AND intent.action=expected_action AND intent.target_credential_id IS NOT DISTINCT FROM expected_target
      AND intent.browser_binding_hash=binding_digest AND ticket.purpose='stepup' AND ticket.policy_version=1
    FOR UPDATE OF proof;
    IF NOT FOUND THEN RETURN; END IF;

    -- Proof credential can intentionally be the removal target (or the
    -- credential backing current bearer), but must be live before mutation.
    PERFORM 1 FROM genesis.prod_credentials AS credential
    WHERE credential.owner_id=selected_owner AND credential.credential_id=evidence.verified_credential_id
      AND credential.revoked_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    IF expected_action='remove-credential' THEN
        PERFORM 1 FROM genesis.prod_credentials AS credential
        WHERE credential.owner_id=selected_owner AND credential.credential_id=expected_target
          AND credential.revoked_at IS NULL FOR UPDATE;
        IF NOT FOUND THEN RETURN; END IF;
    END IF;

    -- All authorization locks are held. Re-read session and clock after
    -- any waits. Only genuinely consumed original stepup tickets qualify.
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND OR current_session.account_id IS DISTINCT FROM selected_owner THEN RETURN; END IF;
    session_deadline:=current_session.session_expires_at;
    observed_at:=clock_timestamp();
    IF evidence.consumed_at IS NOT NULL OR evidence.proof_issued>observed_at OR evidence.proof_expiry<=observed_at
       OR evidence.ticket_used IS NULL OR evidence.ticket_attempts<>1 OR evidence.ticket_used>observed_at
       OR evidence.ticket_used<evidence.ticket_issued OR evidence.ticket_used>=evidence.ticket_expiry
       OR evidence.proof_issued<evidence.ticket_issued OR evidence.proof_issued>evidence.ticket_used
       OR evidence.ticket_used>=evidence.proof_expiry OR evidence.proof_expiry>evidence.ticket_expiry
       OR evidence.proof_expiry>evidence.proof_issued+interval '2 minutes'
       OR evidence.proof_expiry>session_deadline
    THEN RETURN; END IF;
    IF expected_action='remove-credential' AND (SELECT count(*) FROM (
        SELECT 1 FROM genesis.prod_credentials AS credential
        WHERE credential.owner_id=selected_owner AND credential.revoked_at IS NULL
        LIMIT 2) AS active_credentials)<2
    THEN RETURN; END IF;

    BEGIN
        IF expected_action='remove-credential' THEN
            UPDATE genesis.prod_credentials AS credential SET revoked_at=clock_timestamp()
            WHERE credential.owner_id=selected_owner AND credential.credential_id=expected_target
              AND credential.revoked_at IS NULL;
            GET DIAGNOSTICS changed=ROW_COUNT;
            IF changed<>1 THEN RAISE EXCEPTION 'locked removal target changed'; END IF;
        END IF;
        UPDATE genesis.auth_sessions AS session SET revoked_at=clock_timestamp()
        WHERE session.owner_id=selected_owner AND session.revoked_at IS NULL
          AND EXISTS(SELECT 1 FROM genesis.prod_session_grants AS marker
              WHERE marker.owner_id=selected_owner AND marker.token_hash=session.token_hash
                AND (expected_action='revoke-all' OR marker.credential_id=expected_target))
          AND NOT EXISTS(SELECT 1 FROM genesis.alpha_session_grants AS alpha WHERE alpha.token_hash=session.token_hash);
        GET DIAGNOSTICS affected=ROW_COUNT;
        IF expected_action='revoke-all' AND affected<1 THEN
            RAISE EXCEPTION 'revoke-all did not revoke current session';
        END IF;
        IF (expected_action='revoke-all' OR current_credential=expected_target)
           AND NOT EXISTS(SELECT 1 FROM genesis.auth_sessions AS session
               WHERE session.owner_id=selected_owner AND session.token_hash=current_token_digest AND session.revoked_at IS NOT NULL)
        THEN RAISE EXCEPTION 'intentional current token revocation missing'; END IF;

        -- Do NOT authenticate a deliberately revoked current bearer again:
        -- it must now fail. Time, original proof, and exact affected state
        -- control commit. Roll back every mutation if a blocking write ran
        -- beyond the prevalidated proof/current-session effective deadline.
        observed_at:=clock_timestamp();
        IF evidence.proof_expiry<=observed_at OR session_deadline<=observed_at
        THEN RAISE EXCEPTION 'authority reduction expired during write' USING ERRCODE='PZ001'; END IF;
        UPDATE genesis.prod_stepup_grants AS proof SET consumed_at=observed_at
        WHERE proof.grant_hash=grant_digest AND proof.owner_id=selected_owner
          AND proof.session_token_hash=current_token_digest AND proof.consumed_at IS NULL;
        GET DIAGNOSTICS changed=ROW_COUNT;
        IF changed<>1 THEN RAISE EXCEPTION 'locked stepup grant changed'; END IF;
        RETURN QUERY SELECT affected;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN RETURN;
    END;
END;
$$;

CREATE FUNCTION genesis.prod_remove_credential(
    current_token_digest bytea,grant_digest bytea,binding_digest bytea,expected_target bytea
) RETURNS TABLE(revoked_sessions bigint)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT * FROM genesis.prod_apply_stepup_revocation(
        current_token_digest,grant_digest,binding_digest,'remove-credential',expected_target)
$$;
CREATE FUNCTION genesis.prod_revoke_all_sessions(
    current_token_digest bytea,grant_digest bytea,binding_digest bytea
) RETURNS TABLE(revoked_sessions bigint)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT * FROM genesis.prod_apply_stepup_revocation(
        current_token_digest,grant_digest,binding_digest,'revoke-all',NULL::bytea)
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_lifecycle_revoker;
ALTER FUNCTION genesis.prod_apply_stepup_revocation(bytea,bytea,bytea,text,bytea) OWNER TO genesis_prod_lifecycle_revoker;
ALTER FUNCTION genesis.prod_remove_credential(bytea,bytea,bytea,bytea) OWNER TO genesis_prod_lifecycle_revoker;
ALTER FUNCTION genesis.prod_revoke_all_sessions(bytea,bytea,bytea) OWNER TO genesis_prod_lifecycle_revoker;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_lifecycle_revoker;
REVOKE ALL ON FUNCTION genesis.prod_apply_stepup_revocation(bytea,bytea,bytea,text,bytea),
    genesis.prod_remove_credential(bytea,bytea,bytea,bytea),genesis.prod_revoke_all_sessions(bytea,bytea,bytea)
    FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_remove_credential(bytea,bytea,bytea,bytea),
    genesis.prod_revoke_all_sessions(bytea,bytea,bytea) TO genesis_prod_identity_api;
COMMIT;
