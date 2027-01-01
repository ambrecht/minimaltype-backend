-- GENESIS Production Readiness: preauthorized initial onboarding only.
-- The two entrypoints consume already-verified ceremony results from a
-- privileged identity caller. There is deliberately no runtime member, BFF
-- binding, public registration, WebAuthn verifier or production login here.
BEGIN;

CREATE INDEX prod_ceremonies_onboarding_pending_idx
    ON genesis.prod_ceremonies(owner_id, expires_at)
    WHERE purpose = 'register-onboard' AND used_at IS NULL;

GRANT USAGE ON SCHEMA genesis TO genesis_prod_issuer, genesis_prod_identity_api;
GRANT SELECT (owner_id, state), UPDATE (sync_seq)
    ON genesis.accounts TO genesis_prod_issuer;
-- UPDATE privilege is needed for FOR UPDATE, not actual account writes.
CREATE POLICY prod_issuer_account_lookup ON genesis.accounts
    FOR SELECT TO genesis_prod_issuer USING (true);
CREATE POLICY prod_issuer_account_lock ON genesis.accounts
    FOR UPDATE TO genesis_prod_issuer USING (true) WITH CHECK (false);

GRANT SELECT (owner_id, user_handle)
    ON genesis.prod_user_handles TO genesis_prod_issuer;
GRANT SELECT (owner_id, grant_hash, issued_at, expires_at, consumed_at), UPDATE (consumed_at)
    ON genesis.prod_onboarding_grants TO genesis_prod_issuer;
GRANT SELECT (owner_id, credential_id),
    INSERT (owner_id, credential_id, public_key_cose, algorithm, sign_count,
        backup_eligible, backup_state, created_at)
    ON genesis.prod_credentials TO genesis_prod_issuer;
GRANT SELECT (challenge_hash, browser_binding_hash, purpose, policy_version,
        owner_id, onboarding_grant_hash, issued_at, expires_at, used_at, attempt_count),
    INSERT (challenge_hash, browser_binding_hash, purpose, policy_version,
        owner_id, onboarding_grant_hash, issued_at, expires_at),
    UPDATE (used_at, attempt_count)
    ON genesis.prod_ceremonies TO genesis_prod_issuer;
GRANT INSERT (token_hash, owner_id, family_id, created_at, expires_at, last_seen_at)
    ON genesis.auth_sessions TO genesis_prod_issuer;
GRANT INSERT (token_hash, owner_id, credential_id, authenticated_at)
    ON genesis.prod_session_grants TO genesis_prod_issuer;
GRANT EXECUTE ON FUNCTION genesis.p0_session_deadline(timestamptz) TO genesis_prod_issuer;

-- Internal account lock. Every production issuance path orders this lock
-- before grant/ceremony locks, like the existing archive/revocation lock.
CREATE FUNCTION genesis.prod_lock_active_owner(selected_owner uuid) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    observed_state text;
BEGIN
    SELECT account.state INTO observed_state FROM genesis.accounts AS account
    WHERE account.owner_id = selected_owner FOR UPDATE;
    RETURN observed_state IS NOT DISTINCT FROM 'active';
END;
$$;

-- Internal only. The caller has already locked the owner and created or
-- verified the bound credential; the digest is of a fresh Haskell-generated
-- bearer, never a browser-selected token. A collision must throw, not replay.
CREATE FUNCTION genesis.prod_issue_session_for_verified_credential(
    selected_owner uuid, selected_credential bytea, session_digest bytea
) RETURNS TABLE (account_id uuid, session_expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    issued_at timestamptz := date_trunc('milliseconds', clock_timestamp());
    expiry timestamptz := genesis.p0_session_deadline(issued_at);
BEGIN
    INSERT INTO genesis.auth_sessions
        (token_hash, owner_id, family_id, created_at, expires_at, last_seen_at)
    VALUES (session_digest, selected_owner, gen_random_uuid(), issued_at, expiry, issued_at);
    INSERT INTO genesis.prod_session_grants (token_hash, owner_id, credential_id, authenticated_at)
    VALUES (session_digest, selected_owner, selected_credential, issued_at);
    RETURN QUERY SELECT selected_owner, expiry;
END;
$$;

-- Only an existing explicit onboarding grant selects an owner. No browser
-- owner selector and no creation/linking of new/legacy accounts here.
CREATE FUNCTION genesis.prod_issue_initial_onboarding_challenge(
    presented_grant_digest bytea, challenge_digest bytea, binding_digest bytea,
    expected_policy_version integer
) RETURNS TABLE (account_id uuid, user_handle bytea)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    selected_owner uuid;
    owner_grant record;
    observed_at timestamptz;
    challenge_expiry timestamptz;
BEGIN
    IF presented_grant_digest IS NULL OR octet_length(presented_grant_digest) <> 32
       OR challenge_digest IS NULL OR octet_length(challenge_digest) <> 32
       OR binding_digest IS NULL OR octet_length(binding_digest) <> 32
       OR expected_policy_version IS DISTINCT FROM 1 THEN RETURN; END IF;
    SELECT grant_row.owner_id INTO selected_owner FROM genesis.prod_onboarding_grants AS grant_row
    WHERE grant_row.grant_hash = presented_grant_digest;
    IF NOT FOUND OR NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN; END IF;
    SELECT grant_row.issued_at, grant_row.expires_at, grant_row.consumed_at
    INTO owner_grant FROM genesis.prod_onboarding_grants AS grant_row
    WHERE grant_row.owner_id = selected_owner AND grant_row.grant_hash = presented_grant_digest
    FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    observed_at := clock_timestamp();
    IF owner_grant.consumed_at IS NOT NULL OR owner_grant.issued_at > observed_at
       OR owner_grant.expires_at <= observed_at
       OR EXISTS (SELECT 1 FROM genesis.prod_credentials AS credential WHERE credential.owner_id = selected_owner)
       THEN RETURN; END IF;

    -- This cap limits unused outstanding tickets for one locked owner only,
    -- not distributed public registration/network/credential rate limiting.
    IF (SELECT count(*) FROM (
        SELECT challenge_hash FROM genesis.prod_ceremonies
        WHERE owner_id = selected_owner AND purpose = 'register-onboard'
          AND used_at IS NULL AND expires_at > observed_at LIMIT 4
    ) AS outstanding) >= 4 THEN RETURN; END IF;

    challenge_expiry := least(owner_grant.expires_at, observed_at + interval '5 minutes');
    BEGIN
        INSERT INTO genesis.prod_ceremonies (challenge_hash, browser_binding_hash, purpose,
            policy_version, owner_id, onboarding_grant_hash, issued_at, expires_at)
        VALUES (challenge_digest, binding_digest, 'register-onboard', expected_policy_version,
            selected_owner, presented_grant_digest, observed_at, challenge_expiry)
        ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RETURN; END IF;
        -- A conflicting uncommitted global digest may have blocked INSERT.
        -- Never leave a newly inserted expired challenge on that path.
        IF clock_timestamp() >= challenge_expiry THEN
            RAISE EXCEPTION 'onboarding challenge expired while issuing' USING ERRCODE = 'PZ001';
        END IF;
        RETURN QUERY SELECT selected_owner, owner_handle.user_handle
            FROM genesis.prod_user_handles AS owner_handle WHERE owner_handle.owner_id = selected_owner;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN
        RETURN; -- inner subtransaction rolled back only this known domain expiry
    END;
END;
$$;

-- The identity verifier is a trusted caller of this *verified result*
-- transition. Haskell/BFF verification and runtime routing are not wired.
CREATE FUNCTION genesis.prod_complete_verified_initial_onboarding(
    presented_grant_digest bytea, challenge_digest bytea, binding_digest bytea,
    expected_policy_version integer, expected_user_handle bytea,
    new_credential_id bytea, new_public_key_cose bytea, new_algorithm integer,
    new_sign_count bigint, new_backup_eligible boolean, new_backup_state boolean,
    session_digest bytea
) RETURNS TABLE (account_id uuid, session_expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    selected_owner uuid;
    owner_grant record;
    ceremony record;
    observed_at timestamptz;
    completed_grant record;
BEGIN
    IF presented_grant_digest IS NULL OR octet_length(presented_grant_digest) <> 32
       OR challenge_digest IS NULL OR octet_length(challenge_digest) <> 32
       OR binding_digest IS NULL OR octet_length(binding_digest) <> 32
       OR expected_policy_version IS DISTINCT FROM 1
       OR expected_user_handle IS NULL OR octet_length(expected_user_handle) <> 32
       OR new_credential_id IS NULL OR octet_length(new_credential_id) NOT BETWEEN 1 AND 1023
       OR new_public_key_cose IS NULL OR octet_length(new_public_key_cose) NOT BETWEEN 1 AND 4096
       OR new_algorithm IS NULL OR new_algorithm NOT IN (-7, -257)
       OR new_sign_count IS NULL OR new_sign_count NOT BETWEEN 0 AND 4294967295
       OR new_backup_eligible IS NULL OR new_backup_state IS NULL
       OR (new_backup_state AND NOT new_backup_eligible)
       OR session_digest IS NULL OR octet_length(session_digest) <> 32 THEN RETURN; END IF;

    SELECT grant_row.owner_id INTO selected_owner FROM genesis.prod_onboarding_grants AS grant_row
    WHERE grant_row.grant_hash = presented_grant_digest;
    IF NOT FOUND OR NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN; END IF;
    SELECT grant_row.issued_at, grant_row.expires_at, grant_row.consumed_at
    INTO owner_grant FROM genesis.prod_onboarding_grants AS grant_row
    WHERE grant_row.owner_id = selected_owner AND grant_row.grant_hash = presented_grant_digest
    FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;

    SELECT ticket.browser_binding_hash, ticket.purpose, ticket.policy_version,
           ticket.issued_at, ticket.expires_at, ticket.used_at, ticket.attempt_count
    INTO ceremony FROM genesis.prod_ceremonies AS ticket
    WHERE ticket.challenge_hash = challenge_digest AND ticket.owner_id = selected_owner
      AND ticket.onboarding_grant_hash = presented_grant_digest
    FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    observed_at := clock_timestamp();
    IF owner_grant.consumed_at IS NOT NULL OR owner_grant.issued_at > observed_at
       OR owner_grant.expires_at <= observed_at
       OR ceremony.purpose IS DISTINCT FROM 'register-onboard'
       OR ceremony.browser_binding_hash IS DISTINCT FROM binding_digest
       OR ceremony.policy_version IS DISTINCT FROM expected_policy_version
       OR ceremony.issued_at > observed_at OR ceremony.expires_at <= observed_at
       OR ceremony.used_at IS NOT NULL OR ceremony.attempt_count >= 5
       OR NOT EXISTS (SELECT 1 FROM genesis.prod_user_handles AS owner_handle
           WHERE owner_handle.owner_id = selected_owner AND owner_handle.user_handle = expected_user_handle)
       OR EXISTS (SELECT 1 FROM genesis.prod_credentials AS credential WHERE credential.owner_id = selected_owner)
       THEN RETURN; END IF;

    BEGIN
        -- Never reassign/upsert an existing credential, even across owners.
        INSERT INTO genesis.prod_credentials (owner_id, credential_id, public_key_cose, algorithm,
            sign_count, backup_eligible, backup_state, created_at)
        VALUES (selected_owner, new_credential_id, new_public_key_cose, new_algorithm,
            new_sign_count, new_backup_eligible, new_backup_state, observed_at)
        ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RETURN; END IF;
        observed_at := clock_timestamp();
        IF owner_grant.expires_at <= observed_at OR ceremony.expires_at <= observed_at THEN
            RAISE EXCEPTION 'onboarding expired during credential insertion' USING ERRCODE = 'PZ001';
        END IF;

        -- Fresh token insertion may also wait for an uncommitted unique hash.
        -- A duplicate token raises a real storage error and rolls back every
        -- mutation in this statement; never turn it into a replayed grant.
        SELECT * INTO STRICT completed_grant FROM genesis.prod_issue_session_for_verified_credential(
            selected_owner, new_credential_id, session_digest);
        observed_at := clock_timestamp();
        IF owner_grant.expires_at <= observed_at OR ceremony.expires_at <= observed_at THEN
            RAISE EXCEPTION 'onboarding expired during session insertion' USING ERRCODE = 'PZ001';
        END IF;

        -- These exact grant and ticket rows remain locked. Only after all
        -- potentially blocking inserts and a fresh expiry check consume both.
        UPDATE genesis.prod_onboarding_grants SET consumed_at = observed_at
        WHERE owner_id = selected_owner AND grant_hash = presented_grant_digest AND consumed_at IS NULL;
        IF NOT FOUND THEN RAISE EXCEPTION 'onboarding grant changed during locked finalization'; END IF;
        UPDATE genesis.prod_ceremonies SET used_at = observed_at, attempt_count = attempt_count + 1
        WHERE challenge_hash = challenge_digest AND owner_id = selected_owner
          AND onboarding_grant_hash = presented_grant_digest AND used_at IS NULL AND attempt_count < 5;
        IF NOT FOUND THEN RAISE EXCEPTION 'onboarding challenge changed during locked finalization'; END IF;
        RETURN QUERY SELECT completed_grant.account_id, completed_grant.session_expires_at;
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN
        -- Roll back credential, session and marker, then uniformly refuse
        -- the expired verified result. Unexpected failures still throw.
        RETURN;
    END;
END;
$$;

GRANT CREATE ON SCHEMA genesis TO genesis_prod_issuer;
ALTER FUNCTION genesis.prod_lock_active_owner(uuid) OWNER TO genesis_prod_issuer;
ALTER FUNCTION genesis.prod_issue_session_for_verified_credential(uuid, bytea, bytea) OWNER TO genesis_prod_issuer;
ALTER FUNCTION genesis.prod_issue_initial_onboarding_challenge(bytea, bytea, bytea, integer) OWNER TO genesis_prod_issuer;
ALTER FUNCTION genesis.prod_complete_verified_initial_onboarding(
    bytea, bytea, bytea, integer, bytea, bytea, bytea, integer, bigint, boolean, boolean, bytea)
    OWNER TO genesis_prod_issuer;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_issuer;

REVOKE ALL ON FUNCTION genesis.prod_lock_active_owner(uuid),
    genesis.prod_issue_session_for_verified_credential(uuid, bytea, bytea),
    genesis.prod_issue_initial_onboarding_challenge(bytea, bytea, bytea, integer),
    genesis.prod_complete_verified_initial_onboarding(
        bytea, bytea, bytea, integer, bytea, bytea, bytea, integer, bigint, boolean, boolean, bytea)
    FROM PUBLIC, genesis_app, genesis_auth, genesis_alpha_auth, genesis_identity_maintenance,
    genesis_prod_lookup, genesis_prod_identity_api, genesis_prod_storage_owner;
GRANT EXECUTE ON FUNCTION genesis.prod_issue_initial_onboarding_challenge(bytea, bytea, bytea, integer),
    genesis.prod_complete_verified_initial_onboarding(
        bytea, bytea, bytea, integer, bytea, bytea, bytea, integer, bigint, boolean, boolean, bytea)
    TO genesis_prod_identity_api;
-- The API group is NOLOGIN with no membership in the packaged or ordinary
-- runtime. Only disposable tests may explicitly SET ROLE to exercise it.
COMMIT;
