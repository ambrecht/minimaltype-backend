-- Disabled, action-bound recent-UV verified-result evidence ONLY.
-- No credential removal/enrollment, revoke-all, new session or runtime member.
BEGIN;
ALTER TABLE genesis.prod_ceremonies ADD CONSTRAINT prod_ceremony_intent_exact
    UNIQUE(challenge_hash,owner_id,session_token_hash,purpose,stepup_action,browser_binding_hash);

-- Existing stepup-shaped tickets alone are NOT evidence. The target/action
-- is fixed before the verifier assertion, linked to the exact ticket tuple.
CREATE TABLE genesis.prod_stepup_intents (
    challenge_hash bytea PRIMARY KEY CHECK(octet_length(challenge_hash)=32),
    owner_id uuid NOT NULL,
    session_token_hash bytea NOT NULL CHECK(octet_length(session_token_hash)=32),
    purpose text NOT NULL DEFAULT 'stepup' CHECK(purpose='stepup'),
    action text NOT NULL CHECK(action IN ('add-credential','remove-credential','revoke-all')),
    browser_binding_hash bytea NOT NULL CHECK(octet_length(browser_binding_hash)=32),
    target_credential_id bytea CHECK(octet_length(target_credential_id) BETWEEN 1 AND 1023),
    CHECK ((action='remove-credential')=(target_credential_id IS NOT NULL)),
    UNIQUE(challenge_hash,owner_id,session_token_hash),
    FOREIGN KEY(challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash)
        REFERENCES genesis.prod_ceremonies(challenge_hash,owner_id,session_token_hash,purpose,stepup_action,browser_binding_hash)
        ON DELETE CASCADE,
    FOREIGN KEY(owner_id,target_credential_id)
        REFERENCES genesis.prod_credentials(owner_id,credential_id) ON DELETE RESTRICT
);

-- No duplicated nullable action/target: resolve the exact immutable intent.
-- Evidence is not a bearer session; no lifecycle consumption entrypoint yet.
CREATE TABLE genesis.prod_stepup_grants (
    grant_hash bytea PRIMARY KEY CHECK(octet_length(grant_hash)=32),
    challenge_hash bytea UNIQUE NOT NULL CHECK(octet_length(challenge_hash)=32),
    owner_id uuid NOT NULL,
    session_token_hash bytea NOT NULL CHECK(octet_length(session_token_hash)=32),
    verified_credential_id bytea NOT NULL CHECK(octet_length(verified_credential_id) BETWEEN 1 AND 1023),
    issued_at timestamptz NOT NULL CHECK(isfinite(issued_at)),
    expires_at timestamptz NOT NULL CHECK(isfinite(expires_at)),
    consumed_at timestamptz,
    CHECK(expires_at>issued_at AND expires_at<=issued_at+interval '5 minutes'),
    CHECK(consumed_at IS NULL OR (isfinite(consumed_at) AND consumed_at>=issued_at AND consumed_at<expires_at)),
    FOREIGN KEY(challenge_hash,owner_id,session_token_hash)
        REFERENCES genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash) ON DELETE CASCADE,
    FOREIGN KEY(owner_id,verified_credential_id)
        REFERENCES genesis.prod_credentials(owner_id,credential_id) ON DELETE RESTRICT
);
CREATE INDEX prod_stepup_grants_expiry_idx ON genesis.prod_stepup_grants(expires_at);

CREATE FUNCTION genesis.prod_preserve_stepup_intent() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,genesis,pg_temp
AS $$
BEGIN
    IF NEW IS DISTINCT FROM OLD THEN RAISE EXCEPTION 'stepup intent immutable' USING ERRCODE='23514'; END IF;
    RETURN NEW;
END;
$$;
CREATE FUNCTION genesis.prod_preserve_stepup_grant() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,genesis,pg_temp
AS $$
BEGIN
    IF NEW.grant_hash IS DISTINCT FROM OLD.grant_hash
       OR NEW.challenge_hash IS DISTINCT FROM OLD.challenge_hash
       OR NEW.owner_id IS DISTINCT FROM OLD.owner_id
       OR NEW.session_token_hash IS DISTINCT FROM OLD.session_token_hash
       OR NEW.verified_credential_id IS DISTINCT FROM OLD.verified_credential_id
       OR NEW.issued_at IS DISTINCT FROM OLD.issued_at
       OR NEW.expires_at IS DISTINCT FROM OLD.expires_at
       OR (OLD.consumed_at IS NOT NULL AND NEW.consumed_at IS DISTINCT FROM OLD.consumed_at)
    THEN RAISE EXCEPTION 'stepup evidence immutable' USING ERRCODE='23514'; END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER prod_stepup_intent_immutable BEFORE UPDATE ON genesis.prod_stepup_intents
    FOR EACH ROW EXECUTE FUNCTION genesis.prod_preserve_stepup_intent();
CREATE TRIGGER prod_stepup_grant_immutable BEFORE UPDATE ON genesis.prod_stepup_grants
    FOR EACH ROW EXECUTE FUNCTION genesis.prod_preserve_stepup_grant();
GRANT CREATE ON SCHEMA genesis TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_stepup_intents OWNER TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_stepup_grants OWNER TO genesis_prod_storage_owner;
ALTER FUNCTION genesis.prod_preserve_stepup_intent() OWNER TO genesis_prod_storage_owner;
ALTER FUNCTION genesis.prod_preserve_stepup_grant() OWNER TO genesis_prod_storage_owner;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_storage_owner;
REVOKE ALL ON genesis.prod_stepup_intents,genesis.prod_stepup_grants FROM PUBLIC;
REVOKE ALL ON FUNCTION genesis.prod_preserve_stepup_intent(),genesis.prod_preserve_stepup_grant() FROM PUBLIC;

CREATE ROLE genesis_prod_stepup_issuer
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_stepup_issuer;
-- Unlike initial onboarding/authentication issuer this definer cannot mint,
-- revoke or extend sessions, provision accounts, or insert credentials.
GRANT EXECUTE ON FUNCTION genesis.prod_lock_active_owner(uuid),genesis.prod_authenticate_session(bytea)
    TO genesis_prod_stepup_issuer;
GRANT SELECT(owner_id,user_handle) ON genesis.prod_user_handles TO genesis_prod_stepup_issuer;
GRANT SELECT(owner_id,credential_id,sign_count,backup_eligible,backup_state,revoked_at),
    UPDATE(sign_count,backup_state) ON genesis.prod_credentials TO genesis_prod_stepup_issuer;
GRANT SELECT(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,
        stepup_action,issued_at,expires_at,used_at,attempt_count),
    INSERT(challenge_hash,browser_binding_hash,purpose,policy_version,owner_id,session_token_hash,
        stepup_action,issued_at,expires_at),
    UPDATE(used_at,attempt_count) ON genesis.prod_ceremonies TO genesis_prod_stepup_issuer;
GRANT SELECT(challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash,target_credential_id),
    INSERT(challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash,target_credential_id)
    ON genesis.prod_stepup_intents TO genesis_prod_stepup_issuer;
GRANT INSERT(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at)
    ON genesis.prod_stepup_grants TO genesis_prod_stepup_issuer;
GRANT SELECT(owner_id,session_token_hash,stepup_action) ON genesis.prod_ceremonies TO genesis_prod_lookup;
GRANT SELECT(challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash,target_credential_id)
    ON genesis.prod_stepup_intents TO genesis_prod_lookup;

-- Resolve only from an already active production bearer; exact action and
-- optional target must be explicit. No arbitrary caller owner selector.
CREATE FUNCTION genesis.prod_issue_stepup_challenge(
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
       OR expected_action IS NULL OR expected_action NOT IN ('add-credential','remove-credential','revoke-all')
       OR ((expected_action='remove-credential')<>(expected_target IS NOT NULL))
       OR (expected_target IS NOT NULL AND octet_length(expected_target) NOT BETWEEN 1 AND 1023)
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
    IF challenge_expiry<=observed_at OR (expected_target IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM genesis.prod_credentials AS target
        WHERE target.owner_id=selected_owner AND target.credential_id=expected_target AND target.revoked_at IS NULL))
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
            browser_binding_hash,target_credential_id)
        VALUES(challenge_digest,selected_owner,current_token_digest,'stepup',expected_action,binding_digest,expected_target);
        IF challenge_expiry<=clock_timestamp()
           OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(current_token_digest) AS active
                         WHERE active.account_id=selected_owner)
           OR (expected_target IS NOT NULL AND NOT EXISTS(
               SELECT 1 FROM genesis.prod_credentials AS target
               WHERE target.owner_id=selected_owner AND target.credential_id=expected_target AND target.revoked_at IS NULL))
        THEN RAISE EXCEPTION 'stepup issue expired or invalid during insertion' USING ERRCODE='PZ001'; END IF;
        RETURN true;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN RETURN false;
    END;
END;
$$;

CREATE FUNCTION genesis.prod_stepup_credential(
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
      AND intent.action=expected_action AND intent.target_credential_id IS NOT DISTINCT FROM expected_target
      AND ticket.purpose='stepup' AND ticket.policy_version=expected_policy_version AND expected_policy_version=1
      AND ticket.issued_at<=clock_timestamp() AND ticket.expires_at>clock_timestamp()
      AND ticket.used_at IS NULL AND ticket.attempt_count<5
      AND credential.credential_id=presented_credential_id AND handle.user_handle=presented_user_handle
      AND credential.revoked_at IS NULL
      AND (intent.target_credential_id IS NULL OR EXISTS(
          SELECT 1 FROM genesis.prod_credentials AS target WHERE target.owner_id=intent.owner_id
            AND target.credential_id=intent.target_credential_id AND target.revoked_at IS NULL))
$$;

-- Trusted verifier asserts actual UV and verified signature/flags. SQL
-- boolean does NOT prove authenticator cryptographic verification.
CREATE FUNCTION genesis.prod_complete_verified_stepup(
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
       OR expected_action IS NULL OR expected_action NOT IN ('add-credential','remove-credential','revoke-all')
       OR ((expected_action='remove-credential')<>(expected_target IS NOT NULL))
       OR (expected_target IS NOT NULL AND octet_length(expected_target) NOT BETWEEN 1 AND 1023)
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
      AND intent.action=expected_action AND intent.target_credential_id IS NOT DISTINCT FROM expected_target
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
       OR (expected_target IS NOT NULL AND NOT EXISTS(
           SELECT 1 FROM genesis.prod_credentials AS target
           WHERE target.owner_id=selected_owner AND target.credential_id=expected_target AND target.revoked_at IS NULL))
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
           OR (expected_target IS NOT NULL AND NOT EXISTS(
               SELECT 1 FROM genesis.prod_credentials AS target
               WHERE target.owner_id=selected_owner AND target.credential_id=expected_target AND target.revoked_at IS NULL))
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

GRANT CREATE ON SCHEMA genesis TO genesis_prod_stepup_issuer,genesis_prod_lookup;
ALTER FUNCTION genesis.prod_issue_stepup_challenge(bytea,bytea,bytea,integer,text,bytea) OWNER TO genesis_prod_stepup_issuer;
ALTER FUNCTION genesis.prod_stepup_credential(bytea,bytea,bytea,integer,text,bytea,bytea,bytea) OWNER TO genesis_prod_lookup;
ALTER FUNCTION genesis.prod_complete_verified_stepup(bytea,bytea,bytea,integer,text,bytea,bytea,bytea,bigint,bigint,boolean,boolean,boolean,boolean,bytea)
    OWNER TO genesis_prod_stepup_issuer;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_stepup_issuer,genesis_prod_lookup;
REVOKE ALL ON FUNCTION genesis.prod_issue_stepup_challenge(bytea,bytea,bytea,integer,text,bytea),
    genesis.prod_stepup_credential(bytea,bytea,bytea,integer,text,bytea,bytea,bytea),
    genesis.prod_complete_verified_stepup(bytea,bytea,bytea,integer,text,bytea,bytea,bytea,bigint,bigint,boolean,boolean,boolean,boolean,bytea)
    FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_issue_stepup_challenge(bytea,bytea,bytea,integer,text,bytea),
    genesis.prod_stepup_credential(bytea,bytea,bytea,integer,text,bytea,bytea,bytea),
    genesis.prod_complete_verified_stepup(bytea,bytea,bytea,integer,text,bytea,bytea,bytea,bigint,bigint,boolean,boolean,boolean,boolean,bytea)
    TO genesis_prod_identity_api;
COMMIT;
