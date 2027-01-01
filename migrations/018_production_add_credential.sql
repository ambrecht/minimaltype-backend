-- Disabled additional credential registration, one exact ticket per action
-- proof. No account creation, auth-session minting, revoke or recovery.
BEGIN;
ALTER TABLE genesis.prod_stepup_grants ADD CONSTRAINT prod_stepup_grant_add_exact
    UNIQUE(grant_hash,challenge_hash,owner_id,session_token_hash);
ALTER TABLE genesis.prod_stepup_intents ADD CONSTRAINT prod_stepup_intent_add_exact
    UNIQUE(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash);

CREATE TABLE genesis.prod_add_intents (
    registration_challenge_hash bytea PRIMARY KEY CHECK(octet_length(registration_challenge_hash)=32),
    source_grant_hash bytea UNIQUE NOT NULL CHECK(octet_length(source_grant_hash)=32),
    source_challenge_hash bytea NOT NULL CHECK(octet_length(source_challenge_hash)=32),
    owner_id uuid NOT NULL,
    session_token_hash bytea NOT NULL CHECK(octet_length(session_token_hash)=32),
    purpose text NOT NULL DEFAULT 'register-add' CHECK(purpose='register-add'),
    action text NOT NULL DEFAULT 'add-credential' CHECK(action='add-credential'),
    browser_binding_hash bytea NOT NULL CHECK(octet_length(browser_binding_hash)=32),
    CHECK(registration_challenge_hash<>source_challenge_hash),
    CONSTRAINT prod_add_registration_exact_fk FOREIGN KEY(
        registration_challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash)
        REFERENCES genesis.prod_ceremonies(challenge_hash,owner_id,session_token_hash,purpose,stepup_action,browser_binding_hash)
        ON DELETE NO ACTION DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(source_grant_hash,source_challenge_hash,owner_id,session_token_hash)
        REFERENCES genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash) ON DELETE CASCADE,
    CONSTRAINT prod_add_source_intent_exact_fk FOREIGN KEY(
        source_challenge_hash,owner_id,session_token_hash,action,browser_binding_hash)
        REFERENCES genesis.prod_stepup_intents(challenge_hash,owner_id,session_token_hash,action,browser_binding_hash)
        ON DELETE NO ACTION DEFERRABLE INITIALLY DEFERRED
);
-- A registration ticket cannot be separately purged while its proof mapping
-- remains. Source proof removal cascades mapping; complete session cascade
-- is valid after deferred FK validation. No runtime deletion granted.
CREATE FUNCTION genesis.prod_preserve_add_intent() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,genesis,pg_temp
AS $$
BEGIN
    IF NEW IS DISTINCT FROM OLD THEN RAISE EXCEPTION 'additional registration intent immutable' USING ERRCODE='23514'; END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER prod_add_intent_immutable BEFORE UPDATE ON genesis.prod_add_intents
    FOR EACH ROW EXECUTE FUNCTION genesis.prod_preserve_add_intent();
GRANT CREATE ON SCHEMA genesis TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_add_intents OWNER TO genesis_prod_storage_owner;
ALTER FUNCTION genesis.prod_preserve_add_intent() OWNER TO genesis_prod_storage_owner;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_storage_owner;
REVOKE ALL ON genesis.prod_add_intents FROM PUBLIC;
REVOKE ALL ON FUNCTION genesis.prod_preserve_add_intent() FROM PUBLIC;

CREATE ROLE genesis_prod_add_issuer
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_add_issuer;
GRANT EXECUTE ON FUNCTION genesis.prod_lock_active_owner(uuid),genesis.prod_authenticate_session(bytea)
    TO genesis_prod_add_issuer;
GRANT SELECT(owner_id,user_handle) ON genesis.prod_user_handles TO genesis_prod_add_issuer;
GRANT SELECT(owner_id,credential_id,revoked_at),
    INSERT(owner_id,credential_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state,created_at)
    ON genesis.prod_credentials TO genesis_prod_add_issuer;
GRANT SELECT(grant_hash,challenge_hash,owner_id,session_token_hash,verified_credential_id,issued_at,expires_at,consumed_at),UPDATE(consumed_at)
    ON genesis.prod_stepup_grants TO genesis_prod_add_issuer;
GRANT SELECT(challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash,target_credential_id)
    ON genesis.prod_stepup_intents TO genesis_prod_add_issuer;
GRANT SELECT(challenge_hash,owner_id,session_token_hash,purpose,policy_version,stepup_action,browser_binding_hash,
        issued_at,expires_at,used_at,attempt_count),
    INSERT(challenge_hash,owner_id,session_token_hash,purpose,policy_version,stepup_action,browser_binding_hash,issued_at,expires_at),
    UPDATE(used_at,attempt_count) ON genesis.prod_ceremonies TO genesis_prod_add_issuer;
GRANT SELECT(registration_challenge_hash,source_grant_hash,source_challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash),
    INSERT(registration_challenge_hash,source_grant_hash,source_challenge_hash,owner_id,session_token_hash,purpose,action,browser_binding_hash)
    ON genesis.prod_add_intents TO genesis_prod_add_issuer;

-- Lock-only helpers use already authorized lifecycle revoker's exact row
-- privileges; add issuer receives no raw session revocation/update or
-- credential UPDATE grant. Owner lock must be acquired by private caller.
CREATE FUNCTION genesis.prod_add_lock_current(selected_owner uuid,current_token_digest bytea) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
BEGIN
    PERFORM 1 FROM genesis.auth_sessions AS session
    WHERE session.owner_id=selected_owner AND session.token_hash=current_token_digest AND session.revoked_at IS NULL
    FOR UPDATE;
    RETURN FOUND;
END;
$$;
CREATE FUNCTION genesis.prod_add_lock_verifier(selected_owner uuid,proof_credential_id bytea) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
BEGIN
    PERFORM 1 FROM genesis.prod_credentials AS credential
    WHERE credential.owner_id=selected_owner AND credential.credential_id=proof_credential_id AND credential.revoked_at IS NULL
    FOR UPDATE;
    RETURN FOUND;
END;
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_lifecycle_revoker;
ALTER FUNCTION genesis.prod_add_lock_current(uuid,bytea) OWNER TO genesis_prod_lifecycle_revoker;
ALTER FUNCTION genesis.prod_add_lock_verifier(uuid,bytea) OWNER TO genesis_prod_lifecycle_revoker;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_lifecycle_revoker;
REVOKE ALL ON FUNCTION genesis.prod_add_lock_current(uuid,bytea),genesis.prod_add_lock_verifier(uuid,bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_add_lock_current(uuid,bytea),genesis.prod_add_lock_verifier(uuid,bytea)
    TO genesis_prod_add_issuer;

-- Shared private precondition: owner/current token/proof row in this order.
-- The caller then locks registration ticket (when completing) and verifier
-- credential, avoiding a different lock order between issue and completion.
CREATE FUNCTION genesis.prod_lock_add_evidence(
    current_token_digest bytea,grant_digest bytea,binding_digest bytea
) RETURNS TABLE(bound_owner uuid,source_ticket bytea,proof_credential bytea,proof_deadline timestamptz,current_deadline timestamptz,source_used_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    current_session record;
    resolved_owner uuid;
    evidence record;
    observed_at timestamptz;
BEGIN
    IF current_token_digest IS NULL OR octet_length(current_token_digest)<>32
       OR grant_digest IS NULL OR octet_length(grant_digest)<>32
       OR binding_digest IS NULL OR octet_length(binding_digest)<>32
       OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
    THEN RETURN; END IF;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND THEN RETURN; END IF;
    resolved_owner:=current_session.account_id;
    IF NOT genesis.prod_lock_active_owner(resolved_owner) THEN RETURN; END IF;
    IF NOT genesis.prod_add_lock_current(resolved_owner,current_token_digest) THEN RETURN; END IF;
    SELECT * INTO current_session FROM genesis.prod_authenticate_session(current_token_digest);
    IF NOT FOUND OR current_session.account_id IS DISTINCT FROM resolved_owner THEN RETURN; END IF;
    SELECT proof.challenge_hash,proof.verified_credential_id,proof.issued_at AS proof_issued,
           proof.expires_at AS proof_expiry,proof.consumed_at,
           ticket.issued_at AS ticket_issued,ticket.expires_at AS ticket_expiry,ticket.used_at AS ticket_used,
           ticket.attempt_count AS ticket_attempts
    INTO evidence FROM genesis.prod_stepup_grants AS proof
    JOIN genesis.prod_stepup_intents AS intent ON intent.challenge_hash=proof.challenge_hash
      AND intent.owner_id=proof.owner_id AND intent.session_token_hash=proof.session_token_hash
    JOIN genesis.prod_ceremonies AS ticket ON ticket.challenge_hash=intent.challenge_hash
    WHERE proof.grant_hash=grant_digest AND proof.owner_id=resolved_owner AND proof.session_token_hash=current_token_digest
      AND intent.purpose='stepup' AND intent.action='add-credential' AND intent.target_credential_id IS NULL
      AND intent.browser_binding_hash=binding_digest AND ticket.purpose='stepup' AND ticket.policy_version=1
    FOR UPDATE OF proof;
    IF NOT FOUND THEN RETURN; END IF;
    observed_at:=clock_timestamp();
    IF evidence.consumed_at IS NOT NULL OR evidence.proof_issued>observed_at OR evidence.proof_expiry<=observed_at
       OR evidence.ticket_used IS NULL OR evidence.ticket_attempts<>1 OR evidence.ticket_used>observed_at
       OR evidence.ticket_used<evidence.ticket_issued OR evidence.ticket_used>=evidence.ticket_expiry
       OR evidence.proof_issued<evidence.ticket_issued OR evidence.proof_issued>evidence.ticket_used
       OR evidence.ticket_used>=evidence.proof_expiry OR evidence.proof_expiry>evidence.ticket_expiry
       OR evidence.proof_expiry>evidence.proof_issued+interval '2 minutes'
       OR evidence.proof_expiry>current_session.session_expires_at
    THEN RETURN; END IF;
    RETURN QUERY SELECT resolved_owner,evidence.challenge_hash,evidence.verified_credential_id,
        evidence.proof_expiry,current_session.session_expires_at,evidence.ticket_used;
END;
$$;

CREATE FUNCTION genesis.prod_issue_add_registration_challenge(
    current_token_digest bytea,grant_digest bytea,challenge_digest bytea,binding_digest bytea,expected_policy_version integer
) RETURNS TABLE(account_id uuid,user_handle bytea)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    proof record;
    selected_handle bytea;
    observed_at timestamptz;
    challenge_expiry timestamptz;
BEGIN
    IF challenge_digest IS NULL OR octet_length(challenge_digest)<>32 OR expected_policy_version IS DISTINCT FROM 1
    THEN RETURN; END IF;
    SELECT * INTO proof FROM genesis.prod_lock_add_evidence(current_token_digest,grant_digest,binding_digest);
    IF NOT FOUND THEN RETURN; END IF;
    IF NOT genesis.prod_add_lock_verifier(proof.bound_owner,proof.proof_credential) THEN RETURN; END IF;
    observed_at:=clock_timestamp();
    challenge_expiry:=LEAST(proof.proof_deadline,proof.current_deadline,observed_at+interval '5 minutes');
    IF observed_at<proof.source_used_at OR challenge_expiry<=observed_at OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(current_token_digest) AS active
        WHERE active.account_id=proof.bound_owner)
       OR EXISTS(SELECT 1 FROM genesis.prod_add_intents AS intent WHERE intent.source_grant_hash=grant_digest)
       OR challenge_digest=proof.source_ticket
    THEN RETURN; END IF;
    SELECT handle.user_handle INTO selected_handle FROM genesis.prod_user_handles AS handle WHERE handle.owner_id=proof.bound_owner;
    IF NOT FOUND THEN RETURN; END IF;
    BEGIN
        INSERT INTO genesis.prod_ceremonies(challenge_hash,owner_id,session_token_hash,purpose,policy_version,
            stepup_action,browser_binding_hash,issued_at,expires_at)
        VALUES(challenge_digest,proof.bound_owner,current_token_digest,'register-add',expected_policy_version,
            'add-credential',binding_digest,observed_at,challenge_expiry)
        ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RETURN; END IF;
        INSERT INTO genesis.prod_add_intents(registration_challenge_hash,source_grant_hash,source_challenge_hash,
            owner_id,session_token_hash,purpose,action,browser_binding_hash)
        VALUES(challenge_digest,grant_digest,proof.source_ticket,proof.bound_owner,current_token_digest,
            'register-add','add-credential',binding_digest)
        ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RAISE EXCEPTION 'proof already assigned a registration ticket' USING ERRCODE='PZ001'; END IF;
        IF challenge_expiry<=clock_timestamp()
           OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(current_token_digest) AS active WHERE active.account_id=proof.bound_owner)
           OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials AS credential WHERE credential.owner_id=proof.bound_owner
               AND credential.credential_id=proof.proof_credential AND credential.revoked_at IS NULL)
        THEN RAISE EXCEPTION 'add registration issue expired or invalid during insertion' USING ERRCODE='PZ001'; END IF;
        RETURN QUERY SELECT proof.bound_owner,selected_handle;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN RETURN;
    END;
END;
$$;

CREATE FUNCTION genesis.prod_complete_verified_add_registration(
    current_token_digest bytea,grant_digest bytea,challenge_digest bytea,binding_digest bytea,expected_policy_version integer,
    expected_user_handle bytea,new_credential_id bytea,new_public_key_cose bytea,new_algorithm integer,
    new_sign_count bigint,new_backup_eligible boolean,new_backup_state boolean,verified_uv boolean
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    proof record;
    registration record;
    observed_at timestamptz;
    changed bigint;
BEGIN
    IF challenge_digest IS NULL OR octet_length(challenge_digest)<>32 OR expected_policy_version IS DISTINCT FROM 1
       OR expected_user_handle IS NULL OR octet_length(expected_user_handle)<>32
       OR new_credential_id IS NULL OR octet_length(new_credential_id) NOT BETWEEN 1 AND 1023
       OR new_public_key_cose IS NULL OR octet_length(new_public_key_cose) NOT BETWEEN 1 AND 4096
       OR new_algorithm IS NULL OR new_algorithm NOT IN (-7,-257)
       OR new_sign_count IS NULL OR new_sign_count NOT BETWEEN 0 AND 4294967295
       OR new_backup_eligible IS NULL OR new_backup_state IS NULL OR (new_backup_state AND NOT new_backup_eligible)
       OR verified_uv IS DISTINCT FROM true
    THEN RETURN false; END IF;
    SELECT * INTO proof FROM genesis.prod_lock_add_evidence(current_token_digest,grant_digest,binding_digest);
    IF NOT FOUND THEN RETURN false; END IF;
    SELECT ticket.policy_version,ticket.issued_at,ticket.expires_at,ticket.used_at,ticket.attempt_count
    INTO registration FROM genesis.prod_add_intents AS intent
    JOIN genesis.prod_ceremonies AS ticket ON ticket.challenge_hash=intent.registration_challenge_hash
    WHERE intent.registration_challenge_hash=challenge_digest AND intent.source_grant_hash=grant_digest
      AND intent.source_challenge_hash=proof.source_ticket AND intent.owner_id=proof.bound_owner
      AND intent.session_token_hash=current_token_digest AND intent.browser_binding_hash=binding_digest
      AND intent.purpose='register-add' AND intent.action='add-credential' AND ticket.purpose='register-add'
    FOR UPDATE OF ticket;
    IF NOT FOUND THEN RETURN false; END IF;
    IF NOT genesis.prod_add_lock_verifier(proof.bound_owner,proof.proof_credential) THEN RETURN false; END IF;
    observed_at:=clock_timestamp();
    IF registration.policy_version IS DISTINCT FROM expected_policy_version
       OR registration.issued_at<proof.source_used_at OR registration.issued_at>observed_at OR registration.expires_at<=observed_at
       OR registration.expires_at>proof.proof_deadline OR registration.expires_at>proof.current_deadline
       OR registration.used_at IS NOT NULL OR registration.attempt_count>=5
       OR proof.proof_deadline<=observed_at OR proof.current_deadline<=observed_at
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(current_token_digest) AS active WHERE active.account_id=proof.bound_owner)
       OR NOT EXISTS(SELECT 1 FROM genesis.prod_user_handles AS handle
           WHERE handle.owner_id=proof.bound_owner AND handle.user_handle=expected_user_handle)
    THEN RETURN false; END IF;

    BEGIN
        -- Globally unique canonical ID; never upsert, reassign or reuse. A
        -- duplicate leaves same fresh ticket/proof available for valid retry.
        INSERT INTO genesis.prod_credentials(owner_id,credential_id,public_key_cose,algorithm,
            sign_count,backup_eligible,backup_state,created_at)
        VALUES(proof.bound_owner,new_credential_id,new_public_key_cose,new_algorithm,
            new_sign_count,new_backup_eligible,new_backup_state,observed_at)
        ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RETURN false; END IF;
        observed_at:=clock_timestamp();
        IF proof.proof_deadline<=observed_at OR proof.current_deadline<=observed_at OR registration.expires_at<=observed_at
           OR NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(current_token_digest) AS active WHERE active.account_id=proof.bound_owner)
           OR NOT EXISTS(SELECT 1 FROM genesis.prod_credentials AS credential WHERE credential.owner_id=proof.bound_owner
                AND credential.credential_id=proof.proof_credential AND credential.revoked_at IS NULL)
        THEN RAISE EXCEPTION 'add registration expired or invalid during credential insertion' USING ERRCODE='PZ001'; END IF;
        UPDATE genesis.prod_stepup_grants AS evidence SET consumed_at=observed_at
        WHERE evidence.grant_hash=grant_digest AND evidence.owner_id=proof.bound_owner
          AND evidence.session_token_hash=current_token_digest AND evidence.consumed_at IS NULL;
        GET DIAGNOSTICS changed=ROW_COUNT;
        IF changed<>1 THEN RAISE EXCEPTION 'locked add proof changed'; END IF;
        UPDATE genesis.prod_ceremonies AS ticket SET used_at=observed_at,attempt_count=attempt_count+1
        WHERE ticket.challenge_hash=challenge_digest AND ticket.purpose='register-add'
          AND ticket.used_at IS NULL AND ticket.attempt_count<5;
        GET DIAGNOSTICS changed=ROW_COUNT;
        IF changed<>1 THEN RAISE EXCEPTION 'locked registration ticket changed'; END IF;
        RETURN true;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN RETURN false;
    END;
END;
$$;

GRANT CREATE ON SCHEMA genesis TO genesis_prod_add_issuer;
ALTER FUNCTION genesis.prod_lock_add_evidence(bytea,bytea,bytea) OWNER TO genesis_prod_add_issuer;
ALTER FUNCTION genesis.prod_issue_add_registration_challenge(bytea,bytea,bytea,bytea,integer) OWNER TO genesis_prod_add_issuer;
ALTER FUNCTION genesis.prod_complete_verified_add_registration(bytea,bytea,bytea,bytea,integer,bytea,bytea,bytea,integer,bigint,boolean,boolean,boolean)
    OWNER TO genesis_prod_add_issuer;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_add_issuer;
REVOKE ALL ON FUNCTION genesis.prod_lock_add_evidence(bytea,bytea,bytea),
    genesis.prod_issue_add_registration_challenge(bytea,bytea,bytea,bytea,integer),
    genesis.prod_complete_verified_add_registration(bytea,bytea,bytea,bytea,integer,bytea,bytea,bytea,integer,bigint,boolean,boolean,boolean)
    FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_issue_add_registration_challenge(bytea,bytea,bytea,bytea,integer),
    genesis.prod_complete_verified_add_registration(bytea,bytea,bytea,bytea,integer,bytea,bytea,bytea,integer,bigint,boolean,boolean,boolean)
    TO genesis_prod_identity_api;
COMMIT;
