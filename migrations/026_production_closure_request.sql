-- Request-only account closure. No account state, credentials, sessions or
-- writing data are changed. Current account authority remains active.
BEGIN;
ALTER TABLE genesis.prod_ceremonies DROP CONSTRAINT prod_ceremonies_stepup_action_check,
    ADD CONSTRAINT prod_ceremonies_stepup_action_check
        CHECK(stepup_action IN ('add-credential','remove-credential','revoke-all','revoke-session','export','delete-account','request-closure','cancel-closure'));
ALTER TABLE genesis.prod_stepup_intents DROP CONSTRAINT prod_stepup_intents_action_check,
    ADD CONSTRAINT prod_stepup_intents_action_check
        CHECK(action IN ('add-credential','remove-credential','revoke-all','revoke-session','request-closure','cancel-closure'));
CREATE TABLE genesis.prod_closure_requests (
    owner_id uuid PRIMARY KEY REFERENCES genesis.accounts(owner_id) ON DELETE CASCADE,
    requested_at timestamptz NOT NULL CHECK(isfinite(requested_at)),
    cancelled_at timestamptz CHECK(cancelled_at IS NULL OR (isfinite(cancelled_at) AND cancelled_at>=requested_at))
);
GRANT CREATE ON SCHEMA genesis TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_closure_requests OWNER TO genesis_prod_storage_owner;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_storage_owner;
REVOKE ALL ON genesis.prod_closure_requests FROM PUBLIC;

CREATE OR REPLACE FUNCTION genesis.prod_stepup_target_valid(
    selected_owner uuid,current_token_digest bytea,expected_action text,expected_target bytea
) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT CASE expected_action
    WHEN 'add-credential' THEN expected_target IS NULL
    WHEN 'revoke-all' THEN expected_target IS NULL
    WHEN 'request-closure' THEN expected_target IS NULL
    WHEN 'cancel-closure' THEN expected_target IS NULL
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
       OR expected_action IS NULL OR expected_action NOT IN ('add-credential','remove-credential','revoke-all','revoke-session','request-closure','cancel-closure')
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
       OR expected_action IS NULL OR expected_action NOT IN ('add-credential','remove-credential','revoke-all','revoke-session','request-closure','cancel-closure')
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


CREATE ROLE genesis_prod_closure_writer NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_closure_writer;
GRANT SELECT(owner_id,requested_at,cancelled_at),INSERT(owner_id,requested_at),UPDATE(requested_at,cancelled_at)
    ON genesis.prod_closure_requests TO genesis_prod_closure_writer;
GRANT EXECUTE ON FUNCTION genesis.prod_lock_active_owner(uuid),genesis.prod_authenticate_session(bytea)
    TO genesis_prod_closure_writer;
GRANT SELECT(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at,consumed_at),
    UPDATE(consumed_at) ON genesis.prod_stepup_grants TO genesis_prod_closure_writer;
GRANT SELECT(challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash,target_credential_id,target_session_ref)
    ON genesis.prod_stepup_intents TO genesis_prod_closure_writer;
GRANT SELECT(challenge_hash,purpose,policy_version,issued_at,expires_at,used_at,attempt_count)
    ON genesis.prod_ceremonies TO genesis_prod_closure_writer;
GRANT SELECT(owner_id,credential_id,revoked_at) ON genesis.prod_credentials TO genesis_prod_closure_writer;

CREATE FUNCTION genesis.prod_closure_status(current_token_digest bytea)
RETURNS TABLE(request_status text,requested_at timestamptz,cancelled_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp AS $$
DECLARE selected_owner uuid;
BEGIN
    IF current_token_digest IS NULL OR octet_length(current_token_digest)<>32
       OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed' THEN RETURN; END IF;
    SELECT active.account_id INTO selected_owner FROM genesis.prod_authenticate_session(current_token_digest) active;
    IF NOT FOUND THEN RETURN; END IF;
    IF NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN; END IF;
    RETURN QUERY SELECT CASE WHEN closure.owner_id IS NULL THEN 'none'
                             WHEN closure.cancelled_at IS NULL THEN 'pending' ELSE 'cancelled' END,
                        closure.requested_at,closure.cancelled_at
      FROM genesis.prod_authenticate_session(current_token_digest) active
      LEFT JOIN genesis.prod_closure_requests closure ON closure.owner_id=active.account_id
      WHERE active.account_id=selected_owner;
END $$;

CREATE FUNCTION genesis.prod_apply_closure_request(current_token_digest bytea,grant_digest bytea,binding_digest bytea,expected_action text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp AS $$
DECLARE
    selected_owner uuid;
    current_session record;
    evidence record;
    previous_request record;
    request_exists boolean;
    observed_at timestamptz;
BEGIN
    IF current_token_digest IS NULL OR octet_length(current_token_digest)<>32
       OR grant_digest IS NULL OR octet_length(grant_digest)<>32
       OR binding_digest IS NULL OR octet_length(binding_digest)<>32
       OR expected_action IS NULL OR expected_action NOT IN ('request-closure','cancel-closure')
       OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed' THEN RETURN false; END IF;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND THEN RETURN false; END IF;
    selected_owner:=current_session.account_id;
    IF NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN false; END IF;
    SELECT proof.issued_at AS proof_issued,proof.expires_at AS proof_expiry,
           proof.consumed_at,proof.verified_credential_id,
           ticket.issued_at AS ticket_issued,ticket.expires_at AS ticket_expiry,
           ticket.used_at AS ticket_used,ticket.attempt_count AS ticket_attempts
    INTO evidence FROM genesis.prod_stepup_grants proof
    JOIN genesis.prod_stepup_intents intent ON intent.challenge_hash=proof.challenge_hash
        AND intent.owner_id=proof.owner_id AND intent.session_token_hash=proof.session_token_hash
    JOIN genesis.prod_ceremonies ticket ON ticket.challenge_hash=intent.challenge_hash
    WHERE proof.grant_hash=grant_digest AND proof.owner_id=selected_owner AND proof.session_token_hash=current_token_digest
        AND intent.purpose='stepup' AND intent.action=expected_action AND intent.target_credential_id IS NULL
        AND intent.target_session_ref IS NULL AND intent.browser_binding_hash=binding_digest
        AND ticket.purpose='stepup' AND ticket.policy_version=1 FOR UPDATE OF proof;
    IF NOT FOUND THEN RETURN false; END IF;
    SELECT closure.requested_at,closure.cancelled_at INTO previous_request
    FROM genesis.prod_closure_requests closure WHERE closure.owner_id=selected_owner FOR UPDATE;
    request_exists:=FOUND;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND OR current_session.account_id IS DISTINCT FROM selected_owner THEN RETURN false; END IF;
    observed_at:=clock_timestamp();
    IF evidence.consumed_at IS NOT NULL OR evidence.proof_issued>observed_at OR evidence.proof_expiry<=observed_at
       OR evidence.ticket_used IS NULL OR evidence.ticket_attempts<>1 OR evidence.ticket_used>observed_at
       OR evidence.ticket_used<evidence.ticket_issued OR evidence.ticket_used>=evidence.ticket_expiry
       OR evidence.proof_issued<evidence.ticket_issued OR evidence.proof_issued>evidence.ticket_used
       OR evidence.ticket_used>=evidence.proof_expiry OR evidence.proof_expiry>evidence.ticket_expiry
       OR evidence.proof_expiry>evidence.proof_issued+interval '2 minutes'
       OR evidence.proof_expiry>current_session.session_expires_at
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials credential WHERE credential.owner_id=selected_owner
                     AND credential.credential_id=evidence.verified_credential_id AND credential.revoked_at IS NULL)
    THEN RETURN false; END IF;
    IF expected_action='request-closure' AND request_exists AND
       (previous_request.cancelled_at IS NULL OR evidence.ticket_issued<previous_request.cancelled_at)
    THEN RETURN false; END IF;
    IF expected_action='cancel-closure' AND (NOT request_exists OR previous_request.cancelled_at IS NOT NULL
       OR evidence.ticket_issued<previous_request.requested_at) THEN RETURN false; END IF;
    BEGIN
      IF expected_action='request-closure' THEN
        INSERT INTO genesis.prod_closure_requests(owner_id,requested_at) VALUES(selected_owner,observed_at)
        ON CONFLICT(owner_id) DO UPDATE SET requested_at=EXCLUDED.requested_at,cancelled_at=NULL;
      ELSE
        UPDATE genesis.prod_closure_requests SET cancelled_at=observed_at WHERE owner_id=selected_owner;
      END IF;
      observed_at:=clock_timestamp();
      IF evidence.proof_expiry<=observed_at OR NOT EXISTS(
           SELECT 1 FROM genesis.prod_authenticate_session(current_token_digest) active WHERE active.account_id=selected_owner)
         OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials credential WHERE credential.owner_id=selected_owner
                       AND credential.credential_id=evidence.verified_credential_id AND credential.revoked_at IS NULL)
      THEN RAISE EXCEPTION 'closure request expired during write' USING ERRCODE='PZ001'; END IF;
      UPDATE genesis.prod_stepup_grants SET consumed_at=observed_at WHERE grant_hash=grant_digest
        AND owner_id=selected_owner AND session_token_hash=current_token_digest AND consumed_at IS NULL;
      IF NOT FOUND THEN RAISE EXCEPTION 'locked closure proof changed'; END IF;
      RETURN true;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN RETURN false;
    END;
END $$;
CREATE FUNCTION genesis.prod_submit_closure_request(bytea,bytea,bytea) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp AS $$
  SELECT genesis.prod_apply_closure_request($1,$2,$3,'request-closure')
$$;
CREATE FUNCTION genesis.prod_cancel_closure_request(bytea,bytea,bytea) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp AS $$
  SELECT genesis.prod_apply_closure_request($1,$2,$3,'cancel-closure')
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_closure_writer;
ALTER FUNCTION genesis.prod_closure_status(bytea) OWNER TO genesis_prod_closure_writer;
ALTER FUNCTION genesis.prod_apply_closure_request(bytea,bytea,bytea,text) OWNER TO genesis_prod_closure_writer;
ALTER FUNCTION genesis.prod_submit_closure_request(bytea,bytea,bytea) OWNER TO genesis_prod_closure_writer;
ALTER FUNCTION genesis.prod_cancel_closure_request(bytea,bytea,bytea) OWNER TO genesis_prod_closure_writer;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_closure_writer;
REVOKE ALL ON FUNCTION genesis.prod_closure_status(bytea),genesis.prod_apply_closure_request(bytea,bytea,bytea,text),
    genesis.prod_submit_closure_request(bytea,bytea,bytea),genesis.prod_cancel_closure_request(bytea,bytea,bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_closure_status(bytea),genesis.prod_submit_closure_request(bytea,bytea,bytea),
    genesis.prod_cancel_closure_request(bytea,bytea,bytea) TO genesis_prod_lifecycle_api;
COMMIT;
