-- Additive production session management: independent opaque non-authority
-- identifiers, own live-session inventory and exact action-bound revocation.
BEGIN;
ALTER TABLE genesis.prod_session_grants
    ADD COLUMN session_ref bytea NOT NULL DEFAULT uuid_send(gen_random_uuid())
        CHECK(octet_length(session_ref)=16),
    ADD CONSTRAINT prod_session_ref_unique UNIQUE(owner_id,session_ref);
-- Existing provenance immutable trigger covers the new column as well.
ALTER TABLE genesis.prod_ceremonies DROP CONSTRAINT prod_ceremonies_stepup_action_check,
    ADD CONSTRAINT prod_ceremonies_stepup_action_check
        CHECK(stepup_action IN ('add-credential','remove-credential','revoke-all','revoke-session','export','delete-account'));
ALTER TABLE genesis.prod_stepup_intents DROP CONSTRAINT prod_stepup_intents_action_check,
    ADD COLUMN target_session_ref bytea CHECK(octet_length(target_session_ref)=16),
    ADD CONSTRAINT prod_stepup_intents_action_check
        CHECK(action IN ('add-credential','remove-credential','revoke-all','revoke-session')),
    ADD CONSTRAINT prod_stepup_intents_session_target_shape
        CHECK((action='revoke-session')=(target_session_ref IS NOT NULL)),
    ADD CONSTRAINT prod_stepup_target_session_owner FOREIGN KEY(owner_id,target_session_ref)
        REFERENCES genesis.prod_session_grants(owner_id,session_ref) ON DELETE CASCADE;
CREATE INDEX prod_stepup_target_session_idx ON genesis.prod_stepup_intents(owner_id,target_session_ref)
    WHERE target_session_ref IS NOT NULL;

GRANT SELECT(session_ref) ON genesis.prod_session_grants TO genesis_prod_lookup,genesis_prod_lifecycle_revoker;
GRANT SELECT(target_session_ref),INSERT(target_session_ref) ON genesis.prod_stepup_intents TO genesis_prod_stepup_issuer;
GRANT SELECT(target_session_ref) ON genesis.prod_stepup_intents TO genesis_prod_lookup,genesis_prod_lifecycle_revoker;

-- Private target predicate, never directly executable by runtime callers.
-- The target reference is merely an identifier, not authentication.
CREATE FUNCTION genesis.prod_stepup_target_valid(
    selected_owner uuid,current_token_digest bytea,expected_action text,expected_target bytea
) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT CASE expected_action
    WHEN 'add-credential' THEN expected_target IS NULL
    WHEN 'revoke-all' THEN expected_target IS NULL
    WHEN 'remove-credential' THEN EXISTS(
        SELECT 1 FROM genesis.prod_credentials target
        WHERE target.owner_id=selected_owner AND target.credential_id=expected_target
          AND target.revoked_at IS NULL)
    WHEN 'revoke-session' THEN EXISTS(
        SELECT 1 FROM genesis.prod_session_grants target
        CROSS JOIN LATERAL genesis.prod_authenticate_session(target.token_hash) active
        WHERE target.owner_id=selected_owner AND active.account_id=selected_owner
          AND target.session_ref=expected_target AND target.token_hash<>current_token_digest)
    ELSE false END
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_lookup;
ALTER FUNCTION genesis.prod_stepup_target_valid(uuid,bytea,text,bytea) OWNER TO genesis_prod_lookup;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_lookup;
REVOKE ALL ON FUNCTION genesis.prod_stepup_target_valid(uuid,bytea,text,bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_stepup_target_valid(uuid,bytea,text,bytea)
    TO genesis_prod_stepup_issuer,genesis_prod_lifecycle_revoker;

CREATE OR REPLACE FUNCTION genesis.prod_issue_stepup_challenge(
    current_token_digest bytea,challenge_digest bytea,binding_digest bytea,expected_policy_version integer,
    expected_action text,expected_target bytea
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    current_session record;
    selected_owner uuid;
    observed_at timestamptz;
    challenge_expiry timestamptz;
BEGIN
    IF current_token_digest IS NULL OR octet_length(current_token_digest)<>32
       OR challenge_digest IS NULL OR octet_length(challenge_digest)<>32
       OR binding_digest IS NULL OR octet_length(binding_digest)<>32
       OR expected_policy_version IS DISTINCT FROM 1
       OR expected_action IS NULL OR expected_action NOT IN ('add-credential','remove-credential','revoke-all','revoke-session')
       OR ((expected_action IN ('remove-credential','revoke-session'))<>(expected_target IS NOT NULL))
       OR (expected_action='remove-credential' AND octet_length(expected_target) NOT BETWEEN 1 AND 1023)
       OR (expected_action='revoke-session' AND octet_length(expected_target)<>16)
       OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
    THEN RETURN false; END IF;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND THEN RETURN false; END IF;
    selected_owner:=current_session.account_id;
    IF NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN false; END IF;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND OR current_session.account_id IS DISTINCT FROM selected_owner THEN RETURN false; END IF;
    observed_at:=clock_timestamp();
    challenge_expiry:=LEAST(current_session.session_expires_at,observed_at+interval '5 minutes');
    IF challenge_expiry<=observed_at OR NOT genesis.prod_stepup_target_valid(selected_owner,current_token_digest,expected_action,expected_target)
       OR (SELECT count(*) FROM (
            SELECT 1 FROM genesis.prod_ceremonies AS ticket
            JOIN genesis.prod_stepup_intents AS intent ON intent.challenge_hash=ticket.challenge_hash
            WHERE ticket.owner_id=selected_owner AND ticket.purpose='stepup'
              AND ticket.used_at IS NULL AND ticket.expires_at>observed_at LIMIT 4) AS pending)>=4
    THEN RETURN false; END IF;
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,
            owner_id,session_token_hash,stepup_action,issued_at,expires_at)
        VALUES(challenge_digest,binding_digest,'stepup',expected_policy_version,selected_owner,
            current_token_digest,expected_action,observed_at,challenge_expiry)
        ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RETURN false; END IF;
        INSERT INTO genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,purpose,action,
            browser_binding_hash,target_credential_id,target_session_ref)
        VALUES(challenge_digest,selected_owner,current_token_digest,'stepup',expected_action,binding_digest,
            CASE WHEN expected_action='remove-credential' THEN expected_target END,
            CASE WHEN expected_action='revoke-session' THEN expected_target END);
        IF challenge_expiry<=clock_timestamp()
           OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(current_token_digest) AS active
                         WHERE active.account_id=selected_owner)
           OR NOT genesis.prod_stepup_target_valid(selected_owner,current_token_digest,expected_action,expected_target)
        THEN RAISE EXCEPTION 'stepup issue expired or invalid during insertion' USING ERRCODE='PZ001'; END IF;
        RETURN true;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN RETURN false;
    END;
END;
$$;

CREATE OR REPLACE FUNCTION genesis.prod_stepup_credential(
    current_token_digest bytea,challenge_digest bytea,binding_digest bytea,expected_policy_version integer,
    expected_action text,expected_target bytea,presented_credential_id bytea,presented_user_handle bytea
) RETURNS TABLE(public_key_cose bytea,algorithm integer,sign_count bigint,backup_eligible boolean,backup_state boolean)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT credential.public_key_cose,credential.algorithm,credential.sign_count,
           credential.backup_eligible,credential.backup_state
    FROM genesis.prod_authenticate_session(current_token_digest) AS current_session
    JOIN genesis.prod_stepup_intents AS intent ON intent.owner_id=current_session.account_id
      AND intent.session_token_hash=current_token_digest
    JOIN genesis.prod_ceremonies AS ticket ON ticket.challenge_hash=intent.challenge_hash
    JOIN genesis.prod_credentials AS credential ON credential.owner_id=intent.owner_id
    JOIN genesis.prod_user_handles AS handle ON handle.owner_id=credential.owner_id
    WHERE intent.challenge_hash=challenge_digest AND intent.browser_binding_hash=binding_digest
      AND intent.action=expected_action AND COALESCE(intent.target_credential_id,intent.target_session_ref) IS NOT DISTINCT FROM expected_target
      AND ticket.purpose='stepup' AND ticket.policy_version=expected_policy_version AND expected_policy_version=1
      AND ticket.issued_at<=clock_timestamp() AND ticket.expires_at>clock_timestamp()
      AND ticket.used_at IS NULL AND ticket.attempt_count<5
      AND credential.credential_id=presented_credential_id AND handle.user_handle=presented_user_handle
      AND credential.revoked_at IS NULL
      AND genesis.prod_stepup_target_valid(intent.owner_id,current_token_digest,expected_action,expected_target)
$$;

-- Trusted verifier asserts actual UV and verified signature/flags. SQL
-- boolean does NOT prove authenticator cryptographic verification.
CREATE OR REPLACE FUNCTION genesis.prod_complete_verified_stepup(
    current_token_digest bytea,challenge_digest bytea,binding_digest bytea,expected_policy_version integer,
    expected_action text,expected_target bytea,presented_credential_id bytea,presented_user_handle bytea,
    previous_counter bigint,new_counter bigint,presented_backup_eligible boolean,
    previous_backup_state boolean,new_backup_state boolean,verified_uv boolean,grant_digest bytea
) RETURNS TABLE(account_id uuid,proof_expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    current_session record;
    selected_owner uuid;
    ceremony record;
    stored_credential record;
    observed_at timestamptz;
    proof_expiry timestamptz;
BEGIN
    IF current_token_digest IS NULL OR octet_length(current_token_digest)<>32
       OR challenge_digest IS NULL OR octet_length(challenge_digest)<>32
       OR binding_digest IS NULL OR octet_length(binding_digest)<>32
       OR expected_policy_version IS DISTINCT FROM 1
       OR expected_action IS NULL OR expected_action NOT IN ('add-credential','remove-credential','revoke-all','revoke-session')
       OR ((expected_action IN ('remove-credential','revoke-session'))<>(expected_target IS NOT NULL))
       OR (expected_action='remove-credential' AND octet_length(expected_target) NOT BETWEEN 1 AND 1023)
       OR (expected_action='revoke-session' AND octet_length(expected_target)<>16)
       OR presented_credential_id IS NULL OR octet_length(presented_credential_id) NOT BETWEEN 1 AND 1023
       OR presented_user_handle IS NULL OR octet_length(presented_user_handle)<>32
       OR previous_counter IS NULL OR previous_counter NOT BETWEEN 0 AND 4294967295
       OR new_counter IS NULL OR new_counter NOT BETWEEN 0 AND 4294967295
       OR NOT ((previous_counter=0 AND new_counter=0) OR new_counter>previous_counter)
       OR presented_backup_eligible IS NULL OR previous_backup_state IS NULL OR new_backup_state IS NULL
       OR ((previous_backup_state OR new_backup_state) AND NOT presented_backup_eligible)
       OR verified_uv IS DISTINCT FROM true
       OR grant_digest IS NULL OR octet_length(grant_digest)<>32
    THEN RETURN; END IF;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND THEN RETURN; END IF;
    selected_owner:=current_session.account_id;
    IF NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN; END IF;
    SELECT ticket.policy_version,ticket.issued_at,ticket.expires_at,ticket.used_at,ticket.attempt_count
    INTO ceremony FROM genesis.prod_ceremonies AS ticket
    JOIN genesis.prod_stepup_intents AS intent ON intent.challenge_hash=ticket.challenge_hash
    WHERE intent.challenge_hash=challenge_digest AND intent.owner_id=selected_owner
      AND intent.session_token_hash=current_token_digest AND intent.browser_binding_hash=binding_digest
      AND intent.action=expected_action AND COALESCE(intent.target_credential_id,intent.target_session_ref) IS NOT DISTINCT FROM expected_target
      AND ticket.purpose='stepup' FOR UPDATE OF ticket;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT credential.sign_count,credential.backup_eligible,credential.backup_state,credential.revoked_at
    INTO stored_credential FROM genesis.prod_credentials AS credential
    WHERE credential.owner_id=selected_owner AND credential.credential_id=presented_credential_id
    FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND OR current_session.account_id IS DISTINCT FROM selected_owner THEN RETURN; END IF;
    observed_at:=clock_timestamp();
    proof_expiry:=LEAST(ceremony.expires_at,current_session.session_expires_at,observed_at+interval '2 minutes');
    IF ceremony.policy_version IS DISTINCT FROM expected_policy_version
       OR ceremony.issued_at>observed_at OR proof_expiry<=observed_at
       OR ceremony.used_at IS NOT NULL OR ceremony.attempt_count>=5
       OR stored_credential.revoked_at IS NOT NULL
       OR stored_credential.sign_count IS DISTINCT FROM previous_counter
       OR stored_credential.backup_eligible IS DISTINCT FROM presented_backup_eligible
       OR stored_credential.backup_state IS DISTINCT FROM previous_backup_state
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_user_handles AS handle
           WHERE handle.owner_id=selected_owner AND handle.user_handle=presented_user_handle)
       OR NOT genesis.prod_stepup_target_valid(selected_owner,current_token_digest,expected_action,expected_target)
    THEN RETURN; END IF;
    BEGIN
        UPDATE genesis.prod_credentials AS credential SET sign_count=new_counter,backup_state=new_backup_state
        WHERE credential.owner_id=selected_owner AND credential.credential_id=presented_credential_id
          AND credential.sign_count=previous_counter AND credential.backup_eligible=presented_backup_eligible
          AND credential.backup_state=previous_backup_state AND credential.revoked_at IS NULL;
        IF NOT FOUND THEN RETURN; END IF;
        INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,
            verified_credential_id,issued_at,expires_at)
        VALUES(grant_digest,challenge_digest,selected_owner,current_token_digest,presented_credential_id,observed_at,proof_expiry);
        observed_at:=clock_timestamp();
        IF proof_expiry<=observed_at OR NOT EXISTS(
            SELECT 1 FROM genesis.prod_authenticate_session(current_token_digest) AS active WHERE active.account_id=selected_owner)
           OR NOT genesis.prod_stepup_target_valid(selected_owner,current_token_digest,expected_action,expected_target)
        THEN RAISE EXCEPTION 'stepup evidence expired or invalid during insertion' USING ERRCODE='PZ001'; END IF;
        UPDATE genesis.prod_ceremonies AS ticket SET used_at=observed_at,attempt_count=attempt_count+1
        WHERE ticket.challenge_hash=challenge_digest AND ticket.purpose='stepup'
          AND ticket.used_at IS NULL AND ticket.attempt_count<5;
        IF NOT FOUND THEN RAISE EXCEPTION 'stepup ticket changed during locked finalization'; END IF;
        RETURN QUERY SELECT selected_owner,proof_expiry;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN RETURN;
    END;
END;
$$;

CREATE OR REPLACE FUNCTION genesis.prod_apply_stepup_revocation(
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
       OR expected_action IS NULL OR expected_action NOT IN ('remove-credential','revoke-all','revoke-session')
       OR ((expected_action IN ('remove-credential','revoke-session'))<>(expected_target IS NOT NULL))
       OR (expected_action='remove-credential' AND octet_length(expected_target) NOT BETWEEN 1 AND 1023)
       OR (expected_action='revoke-session' AND octet_length(expected_target)<>16)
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
      AND intent.action=expected_action AND COALESCE(intent.target_credential_id,intent.target_session_ref) IS NOT DISTINCT FROM expected_target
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

    IF expected_action='revoke-session' THEN
        PERFORM 1 FROM genesis.auth_sessions AS target
        JOIN genesis.prod_session_grants AS marker
          ON marker.owner_id=target.owner_id AND marker.token_hash=target.token_hash
        WHERE target.owner_id=selected_owner AND marker.session_ref=expected_target
          AND target.token_hash<>current_token_digest AND target.revoked_at IS NULL
        FOR UPDATE OF target;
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

    IF expected_action='revoke-session'
       AND NOT genesis.prod_stepup_target_valid(selected_owner,current_token_digest,expected_action,expected_target)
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
                AND (expected_action='revoke-all'
                  OR (expected_action='remove-credential' AND marker.credential_id=expected_target)
                  OR (expected_action='revoke-session' AND marker.session_ref=expected_target
                      AND marker.token_hash<>current_token_digest)))
          AND NOT EXISTS(SELECT 1 FROM genesis.alpha_session_grants AS alpha WHERE alpha.token_hash=session.token_hash);
        GET DIAGNOSTICS affected=ROW_COUNT;
        IF expected_action='revoke-session' AND affected<>1 THEN
            RAISE EXCEPTION 'locked target session changed' USING ERRCODE='PZ001';
        END IF;
        IF expected_action='revoke-all' AND affected<1 THEN
            RAISE EXCEPTION 'revoke-all did not revoke current session';
        END IF;
        IF (expected_action='revoke-all' OR (expected_action='remove-credential' AND current_credential=expected_target))
           AND NOT EXISTS(SELECT 1 FROM genesis.auth_sessions AS session
               WHERE session.owner_id=selected_owner AND session.token_hash=current_token_digest AND session.revoked_at IS NOT NULL)
        THEN RAISE EXCEPTION 'intentional current token revocation missing'; END IF;

        -- Do NOT authenticate a deliberately revoked current bearer again:
        -- it must now fail. Time, original proof, and exact affected state
        -- control commit. Roll back every mutation if a blocking write ran
        -- beyond the prevalidated proof/current-session effective deadline.
        observed_at:=clock_timestamp();
        IF evidence.proof_expiry<=observed_at OR session_deadline<=observed_at
           OR (expected_action='revoke-session' AND NOT EXISTS(
               SELECT 1 FROM genesis.prod_authenticate_session(current_token_digest) active
               WHERE active.account_id=selected_owner))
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


CREATE FUNCTION genesis.prod_revoke_other_session(
    current_token_digest bytea,grant_digest bytea,binding_digest bytea,target_session_ref bytea
) RETURNS TABLE(revoked_sessions bigint)
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT * FROM genesis.prod_apply_stepup_revocation(
        current_token_digest,grant_digest,binding_digest,'revoke-session',target_session_ref)
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_lifecycle_revoker;
ALTER FUNCTION genesis.prod_revoke_other_session(bytea,bytea,bytea,bytea) OWNER TO genesis_prod_lifecycle_revoker;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_lifecycle_revoker;
REVOKE ALL ON FUNCTION genesis.prod_revoke_other_session(bytea,bytea,bytea,bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_revoke_other_session(bytea,bytea,bytea,bytea) TO genesis_prod_lifecycle_api;

CREATE ROLE genesis_prod_session_list_reader
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_session_list_reader;
GRANT SELECT(owner_id,session_ref,token_hash,credential_id)
    ON genesis.prod_session_grants TO genesis_prod_session_list_reader;
GRANT SELECT(owner_id,token_hash,created_at)
    ON genesis.auth_sessions TO genesis_prod_session_list_reader;
GRANT EXECUTE ON FUNCTION genesis.prod_authenticate_session(bytea),genesis.prod_lock_active_owner(uuid)
    TO genesis_prod_session_list_reader;
CREATE FUNCTION genesis.prod_list_active_sessions(current_token_digest bytea)
RETURNS TABLE(session_ref bytea,credential_id bytea,created_at timestamptz,expires_at timestamptz,current_session boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    selected_owner uuid;
BEGIN
    IF current_token_digest IS NULL OR octet_length(current_token_digest)<>32
       OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
    THEN RETURN; END IF;
    SELECT active.account_id INTO selected_owner FROM genesis.prod_authenticate_session(current_token_digest) active;
    IF NOT FOUND THEN RETURN; END IF;
    IF NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN; END IF;
    RETURN QUERY
        SELECT marker.session_ref,marker.credential_id,session.created_at,active.session_expires_at,
               marker.token_hash=current_token_digest
        FROM genesis.prod_authenticate_session(current_token_digest) current_authority
        JOIN genesis.prod_session_grants marker ON marker.owner_id=current_authority.account_id
        JOIN genesis.auth_sessions session ON session.owner_id=marker.owner_id AND session.token_hash=marker.token_hash
        CROSS JOIN LATERAL genesis.prod_authenticate_session(marker.token_hash) active
        WHERE current_authority.account_id=selected_owner AND active.account_id=selected_owner
        ORDER BY session.created_at,marker.session_ref LIMIT 101;
END;
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_session_list_reader;
ALTER FUNCTION genesis.prod_list_active_sessions(bytea) OWNER TO genesis_prod_session_list_reader;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_session_list_reader;
REVOKE ALL ON FUNCTION genesis.prod_list_active_sessions(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_list_active_sessions(bytea) TO genesis_prod_lifecycle_api;
COMMIT;
