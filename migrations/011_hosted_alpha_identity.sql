-- Hosted Alpha only. Existing laboratory and private archive grants are preserved.
-- The operator provisions one owner offline; the trusted BFF verifies WebAuthn.
BEGIN;

CREATE ROLE genesis_alpha_auth
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE genesis_alpha_issuer
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_alpha_auth, genesis_alpha_issuer;

CREATE TABLE genesis.alpha_owner (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    owner_id uuid UNIQUE NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE,
    bootstrap_hash bytea CHECK (octet_length(bootstrap_hash) = 32),
    bootstrap_expires_at timestamptz,
    challenge_window_started_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    challenge_count integer NOT NULL DEFAULT 0 CHECK (challenge_count BETWEEN 0 AND 20),
    CHECK ((bootstrap_hash IS NULL) = (bootstrap_expires_at IS NULL))
);
CREATE TABLE genesis.alpha_credentials (
    owner_id uuid PRIMARY KEY REFERENCES genesis.alpha_owner(owner_id) ON DELETE CASCADE,
    credential_id text UNIQUE NOT NULL CHECK (char_length(credential_id) BETWEEN 1 AND 2048)
        CHECK (credential_id ~ '^[A-Za-z0-9_-]+$'),
    public_key text NOT NULL CHECK (char_length(public_key) BETWEEN 1 AND 4096)
        CHECK (public_key ~ '^[A-Za-z0-9_-]+$'),
    counter bigint NOT NULL CHECK (counter BETWEEN 0 AND 4294967295),
    transports text[] NOT NULL CHECK (cardinality(transports) <= 8)
);
CREATE TABLE genesis.alpha_challenges (
    challenge_hash bytea PRIMARY KEY CHECK (octet_length(challenge_hash) = 32),
    owner_id uuid NOT NULL REFERENCES genesis.alpha_owner(owner_id) ON DELETE CASCADE,
    purpose text NOT NULL CHECK (purpose IN ('register', 'authenticate')),
    bootstrap_hash bytea CHECK (octet_length(bootstrap_hash) = 32),
    expires_at timestamptz NOT NULL,
    used_at timestamptz,
    CHECK ((purpose = 'register') = (bootstrap_hash IS NOT NULL))
);
-- Marker binds accepted bearer credentials to this hosted issuance path,
-- rather than accepting an imported laboratory or old mail-login token,
-- even when an operator accidentally introduces one for the same owner.
CREATE TABLE genesis.alpha_session_grants (
    token_hash bytea PRIMARY KEY REFERENCES genesis.auth_sessions ON DELETE CASCADE
);
REVOKE ALL ON genesis.alpha_session_grants FROM PUBLIC;
GRANT SELECT, INSERT ON genesis.alpha_session_grants TO genesis_alpha_issuer;
REVOKE ALL ON genesis.alpha_owner, genesis.alpha_credentials, genesis.alpha_challenges FROM PUBLIC;
GRANT SELECT, UPDATE (bootstrap_hash, bootstrap_expires_at, challenge_window_started_at, challenge_count)
    ON genesis.alpha_owner TO genesis_alpha_issuer;
GRANT SELECT, INSERT, UPDATE (counter) ON genesis.alpha_credentials TO genesis_alpha_issuer;
GRANT SELECT, INSERT, DELETE, UPDATE (used_at) ON genesis.alpha_challenges TO genesis_alpha_issuer;
GRANT SELECT (owner_id, state), UPDATE (sync_seq)
    ON genesis.accounts TO genesis_alpha_issuer;
CREATE POLICY alpha_issuer_account_lookup ON genesis.accounts
    FOR SELECT TO genesis_alpha_issuer USING (true);
CREATE POLICY alpha_issuer_account_lock ON genesis.accounts
    FOR UPDATE TO genesis_alpha_issuer USING (true) WITH CHECK (false);
GRANT INSERT (token_hash, owner_id, family_id, created_at, expires_at, last_seen_at)
    ON genesis.auth_sessions TO genesis_alpha_issuer;
GRANT EXECUTE ON FUNCTION genesis.p0_session_deadline(timestamptz),
    genesis.authenticate_session(bytea), genesis.revoke_token(bytea)
    TO genesis_alpha_issuer;

-- No external identity selector is accepted. account lock orders issuance
-- with revocation and private writes. All ceremonies serialize on singleton.
CREATE FUNCTION genesis.alpha_lock_owner() RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    selected_owner uuid;
    owner_state text;
BEGIN
    SELECT owner_id INTO selected_owner FROM genesis.alpha_owner FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT state INTO owner_state FROM genesis.accounts
    WHERE owner_id = selected_owner FOR UPDATE;
    IF owner_state IS DISTINCT FROM 'active' THEN RETURN NULL; END IF;
    RETURN selected_owner;
END;
$$;

CREATE FUNCTION genesis.alpha_owner_id() RETURNS uuid
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT owner.owner_id FROM genesis.alpha_owner AS owner
    JOIN genesis.accounts AS account ON account.owner_id = owner.owner_id
    WHERE account.state = 'active'
$$;

CREATE FUNCTION genesis.alpha_credentials_for_owner()
RETURNS TABLE (owner_id uuid, credential_id text, public_key text, counter bigint, transports text[])
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT owner.owner_id, key.credential_id, key.public_key, key.counter, key.transports
    FROM genesis.alpha_owner AS owner
    LEFT JOIN genesis.alpha_credentials AS key ON key.owner_id = owner.owner_id
    WHERE owner.owner_id = genesis.alpha_owner_id()
$$;

CREATE FUNCTION genesis.alpha_issue_challenge(
    challenge_digest bytea, intended_purpose text, presented_bootstrap bytea
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    selected_owner uuid;
    observed_at timestamptz;
    existing_credential boolean;
    admitted_count integer;
BEGIN
    IF challenge_digest IS NULL OR octet_length(challenge_digest) <> 32
       OR intended_purpose NOT IN ('register', 'authenticate') THEN RETURN false; END IF;
    selected_owner := genesis.alpha_lock_owner();
    IF selected_owner IS NULL THEN RETURN false; END IF;
    observed_at := clock_timestamp();
    -- This owner-specific rate gate remains in effect even when bootstrap or
    -- credential checks fail. Independent BFF rate limits are defense in depth.
    UPDATE genesis.alpha_owner
    SET challenge_window_started_at = CASE
            WHEN challenge_window_started_at + interval '1 minute' <= observed_at THEN observed_at
            ELSE challenge_window_started_at END,
        challenge_count = CASE
            WHEN challenge_window_started_at + interval '1 minute' <= observed_at THEN 1
            ELSE challenge_count + 1 END
    WHERE owner_id = selected_owner
      AND (challenge_count < 20 OR challenge_window_started_at + interval '1 minute' <= observed_at)
    RETURNING challenge_count INTO admitted_count;
    IF NOT FOUND THEN RETURN false; END IF;

    SELECT EXISTS (SELECT 1 FROM genesis.alpha_credentials WHERE owner_id = selected_owner)
    INTO existing_credential;
    IF intended_purpose = 'register' THEN
        IF existing_credential OR NOT EXISTS (
            SELECT 1 FROM genesis.alpha_owner
            WHERE owner_id = selected_owner AND bootstrap_hash = presented_bootstrap
              AND bootstrap_expires_at > observed_at
        ) THEN RETURN false; END IF;
    ELSIF NOT existing_credential OR presented_bootstrap IS NOT NULL THEN
        RETURN false;
    END IF;
    DELETE FROM genesis.alpha_challenges WHERE expires_at <= observed_at;
    IF (SELECT count(*) FROM genesis.alpha_challenges) >= 100 THEN RETURN false; END IF;
    INSERT INTO genesis.alpha_challenges (challenge_hash, owner_id, purpose, bootstrap_hash, expires_at)
    VALUES (challenge_digest, selected_owner, intended_purpose, presented_bootstrap, observed_at + interval '5 minutes')
    ON CONFLICT DO NOTHING;
    RETURN FOUND;
END;
$$;

-- Internal helper; no runtime principal can call this without passing a
-- verified ceremony through one of the two public definer entrypoints below.
CREATE FUNCTION genesis.alpha_issue_session(selected_owner uuid, session_digest bytea)
RETURNS TABLE (account_id uuid, session_expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    issued_at timestamptz;
    expiry timestamptz;
BEGIN
    issued_at := date_trunc('milliseconds', clock_timestamp());
    expiry := genesis.p0_session_deadline(issued_at);
    INSERT INTO genesis.auth_sessions
        (token_hash, owner_id, family_id, created_at, expires_at, last_seen_at)
    VALUES (session_digest, selected_owner, gen_random_uuid(), issued_at, expiry, issued_at);
    INSERT INTO genesis.alpha_session_grants (token_hash) VALUES (session_digest);
    RETURN QUERY SELECT selected_owner, expiry;
END;
$$;

CREATE FUNCTION genesis.alpha_register_credential(
    challenge_digest bytea, presented_bootstrap bytea, new_credential_id text,
    new_public_key text, new_counter bigint, new_transports text[], session_digest bytea
) RETURNS TABLE (account_id uuid, session_expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    selected_owner uuid;
    observed_at timestamptz;
BEGIN
    selected_owner := genesis.alpha_lock_owner();
    IF selected_owner IS NULL THEN RETURN; END IF;
    observed_at := clock_timestamp();
    IF NOT EXISTS (
        SELECT 1 FROM genesis.alpha_owner
        WHERE owner_id = selected_owner AND bootstrap_hash = presented_bootstrap
          AND bootstrap_expires_at > observed_at
    ) OR EXISTS (
        SELECT 1 FROM genesis.alpha_credentials WHERE owner_id = selected_owner
    ) THEN RETURN; END IF;
    UPDATE genesis.alpha_challenges
    SET used_at = observed_at
    WHERE challenge_hash = challenge_digest AND owner_id = selected_owner
      AND purpose = 'register' AND bootstrap_hash = presented_bootstrap
      AND used_at IS NULL AND expires_at > observed_at;
    IF NOT FOUND THEN RETURN; END IF;
    INSERT INTO genesis.alpha_credentials
        (owner_id, credential_id, public_key, counter, transports)
    VALUES (selected_owner, new_credential_id, new_public_key, new_counter, new_transports);
    UPDATE genesis.alpha_owner
    SET bootstrap_hash = NULL, bootstrap_expires_at = NULL
    WHERE owner_id = selected_owner;
    RETURN QUERY SELECT * FROM genesis.alpha_issue_session(selected_owner, session_digest);
END;
$$;

CREATE FUNCTION genesis.alpha_authenticate_credential(
    challenge_digest bytea, presented_credential_id text,
    previous_counter bigint, new_counter bigint, session_digest bytea
) RETURNS TABLE (account_id uuid, session_expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    selected_owner uuid;
    observed_at timestamptz;
BEGIN
    IF NOT ((previous_counter = 0 AND new_counter = 0) OR new_counter > previous_counter)
       THEN RETURN; END IF;
    selected_owner := genesis.alpha_lock_owner();
    IF selected_owner IS NULL THEN RETURN; END IF;
    observed_at := clock_timestamp();
    IF NOT EXISTS (
        SELECT 1 FROM genesis.alpha_challenges
        WHERE challenge_hash = challenge_digest AND owner_id = selected_owner
          AND purpose = 'authenticate' AND used_at IS NULL AND expires_at > observed_at
    ) THEN RETURN; END IF;
    UPDATE genesis.alpha_credentials SET counter = new_counter
    WHERE owner_id = selected_owner AND credential_id = presented_credential_id
      AND counter = previous_counter;
    IF NOT FOUND THEN RETURN; END IF;
    UPDATE genesis.alpha_challenges SET used_at = observed_at
    WHERE challenge_hash = challenge_digest AND owner_id = selected_owner;
    RETURN QUERY SELECT * FROM genesis.alpha_issue_session(selected_owner, session_digest);
END;
$$;

CREATE FUNCTION genesis.alpha_authenticate_session(token_digest bytea)
RETURNS TABLE (account_id uuid, session_expires_at timestamptz)
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT session.account_id, session.session_expires_at
    FROM genesis.authenticate_session(token_digest) AS session
    WHERE session.account_id = genesis.alpha_owner_id()
      AND EXISTS (SELECT 1 FROM genesis.alpha_session_grants WHERE token_hash = token_digest)
$$;

CREATE FUNCTION genesis.alpha_revoke_session(token_digest bytea) RETURNS boolean
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT CASE WHEN EXISTS (SELECT 1 FROM genesis.alpha_authenticate_session(token_digest))
      THEN genesis.revoke_token(token_digest) ELSE false END
$$;

-- Dedicated non-login owner, narrow grants. No runtime raw table access.
GRANT CREATE ON SCHEMA genesis TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_lock_owner() OWNER TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_owner_id() OWNER TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_credentials_for_owner() OWNER TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_issue_challenge(bytea, text, bytea) OWNER TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_issue_session(uuid, bytea) OWNER TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_register_credential(bytea, bytea, text, text, bigint, text[], bytea)
    OWNER TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_authenticate_credential(bytea, text, bigint, bigint, bytea)
    OWNER TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_authenticate_session(bytea) OWNER TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_revoke_session(bytea) OWNER TO genesis_alpha_issuer;
REVOKE CREATE ON SCHEMA genesis FROM genesis_alpha_issuer;

REVOKE ALL ON FUNCTION genesis.alpha_lock_owner(),
    genesis.alpha_owner_id(), genesis.alpha_credentials_for_owner(),
    genesis.alpha_issue_challenge(bytea, text, bytea), genesis.alpha_issue_session(uuid, bytea),
    genesis.alpha_register_credential(bytea, bytea, text, text, bigint, text[], bytea),
    genesis.alpha_authenticate_credential(bytea, text, bigint, bigint, bytea),
    genesis.alpha_authenticate_session(bytea), genesis.alpha_revoke_session(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.alpha_owner_id() TO genesis_alpha_auth, genesis_app;
GRANT EXECUTE ON FUNCTION genesis.alpha_credentials_for_owner(),
    genesis.alpha_issue_challenge(bytea, text, bytea),
    genesis.alpha_register_credential(bytea, bytea, text, text, bigint, text[], bytea),
    genesis.alpha_authenticate_credential(bytea, text, bigint, bigint, bytea),
    genesis.alpha_authenticate_session(bytea), genesis.alpha_revoke_session(bytea)
    TO genesis_alpha_auth;
COMMIT;
