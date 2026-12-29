-- Isolated development only: one-use verified-email challenge and session
-- issuance. No external email sender or public login endpoint is enabled.
BEGIN;

CREATE ROLE genesis_identity_issuer
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_identity_issuer;

-- A dedicated issuer can create an identity only through the controlled
-- functions. Auth runtime retains credential lookup, not raw token issuance.
REVOKE ALL ON genesis.login_challenges FROM genesis_auth;
REVOKE SELECT ON genesis.identities FROM genesis_auth;
REVOKE SELECT, INSERT, UPDATE (last_seen_at) ON genesis.auth_sessions FROM genesis_auth;

GRANT SELECT (challenge_hash, verified_email_candidate, expires_at, used_at),
      INSERT (challenge_hash, verified_email_candidate, expires_at),
      UPDATE (used_at)
    ON genesis.login_challenges TO genesis_identity_issuer;
GRANT SELECT (issuer, subject, owner_id), INSERT (issuer, subject, owner_id)
    ON genesis.identities TO genesis_identity_issuer;
GRANT INSERT (token_hash, owner_id, family_id, expires_at, last_seen_at)
    ON genesis.auth_sessions TO genesis_identity_issuer;

GRANT SELECT (owner_id, state), INSERT (owner_id), UPDATE (sync_seq)
    ON genesis.accounts TO genesis_identity_issuer;
CREATE POLICY identity_issuer_account_lookup ON genesis.accounts
    FOR SELECT TO genesis_identity_issuer USING (true);
CREATE POLICY identity_issuer_account_create ON genesis.accounts
    FOR INSERT TO genesis_identity_issuer
    WITH CHECK (state = 'active' AND sync_seq = 0);
CREATE POLICY identity_issuer_account_lock ON genesis.accounts
    FOR UPDATE TO genesis_identity_issuer USING (true) WITH CHECK (false);

-- Authenticate an active account via a read-only, narrow definer instead of
-- granting the runtime auth role arbitrary reads of the credential table.
GRANT SELECT (owner_id, state) ON genesis.accounts TO genesis_token_check;
CREATE POLICY identity_authentication_active_account ON genesis.accounts
    FOR SELECT TO genesis_token_check USING (state = 'active');

CREATE FUNCTION genesis.authenticate_token(token_digest bytea) RETURNS uuid
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT session.owner_id
    FROM genesis.auth_sessions AS session
    JOIN genesis.accounts AS account ON account.owner_id = session.owner_id
    WHERE session.token_hash = token_digest
      AND session.revoked_at IS NULL
      AND session.expires_at > clock_timestamp()
      AND session.last_seen_at > clock_timestamp() - interval '7 days'
      AND account.state = 'active'
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_token_check;
ALTER FUNCTION genesis.authenticate_token(bytea) OWNER TO genesis_token_check;
REVOKE CREATE ON SCHEMA genesis FROM genesis_token_check;
REVOKE ALL ON FUNCTION genesis.authenticate_token(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.authenticate_token(bytea) TO genesis_auth;

-- Only keyed 32-byte digests, never raw email addresses or client addresses,
-- are used in rate-limit buckets. The local limits are development defaults.
CREATE TABLE genesis.login_rate_limits (
    key_kind text NOT NULL CHECK (key_kind IN ('address', 'caller')),
    key_digest bytea NOT NULL CHECK (octet_length(key_digest) = 32),
    window_started_at timestamptz NOT NULL,
    request_count integer NOT NULL CHECK (request_count > 0),
    PRIMARY KEY (key_kind, key_digest)
);
REVOKE ALL ON genesis.login_rate_limits FROM PUBLIC;
GRANT SELECT, INSERT, UPDATE ON genesis.login_rate_limits TO genesis_identity_issuer;

CREATE FUNCTION genesis.issue_login_challenge(
    challenge_digest bytea,
    candidate_email text,
    address_key bytea,
    caller_key bytea
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    issued_at timestamptz := clock_timestamp();
BEGIN
    IF challenge_digest IS NULL OR octet_length(challenge_digest) <> 32
       OR address_key IS NULL OR octet_length(address_key) <> 32
       OR caller_key IS NULL OR octet_length(caller_key) <> 32
       OR candidate_email IS NULL OR char_length(candidate_email) NOT BETWEEN 3 AND 254 THEN
        RETURN false;
    END IF;

    -- Atomic caller gate first, then normalized address gate. No count is lost
    -- when simultaneous requests contend on the same key.
    INSERT INTO genesis.login_rate_limits AS bucket
        (key_kind, key_digest, window_started_at, request_count)
    VALUES ('caller', caller_key, issued_at, 1)
    ON CONFLICT (key_kind, key_digest) DO UPDATE
    SET window_started_at = CASE
            WHEN bucket.window_started_at <= issued_at - interval '15 minutes'
            THEN issued_at ELSE bucket.window_started_at END,
        request_count = CASE
            WHEN bucket.window_started_at <= issued_at - interval '15 minutes'
            THEN 1 ELSE bucket.request_count + 1 END
    WHERE bucket.window_started_at <= issued_at - interval '15 minutes'
       OR bucket.request_count < 20;
    IF NOT FOUND THEN
        RETURN false;
    END IF;

    INSERT INTO genesis.login_rate_limits AS bucket
        (key_kind, key_digest, window_started_at, request_count)
    VALUES ('address', address_key, issued_at, 1)
    ON CONFLICT (key_kind, key_digest) DO UPDATE
    SET window_started_at = CASE
            WHEN bucket.window_started_at <= issued_at - interval '15 minutes'
            THEN issued_at ELSE bucket.window_started_at END,
        request_count = CASE
            WHEN bucket.window_started_at <= issued_at - interval '15 minutes'
            THEN 1 ELSE bucket.request_count + 1 END
    WHERE bucket.window_started_at <= issued_at - interval '15 minutes'
       OR bucket.request_count < 5;
    IF NOT FOUND THEN
        RETURN false;
    END IF;

    INSERT INTO genesis.login_challenges
        (challenge_hash, verified_email_candidate, expires_at)
    VALUES (challenge_digest, candidate_email, issued_at + interval '15 minutes')
    ON CONFLICT (challenge_hash) DO NOTHING;
    RETURN FOUND;
END;
$$;

CREATE FUNCTION genesis.redeem_login_challenge(
    challenge_digest bytea,
    session_digest bytea
) RETURNS TABLE (account_id uuid, session_expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    candidate_email text;
    challenge_expiry timestamptz;
    challenge_used timestamptz;
    verified_owner uuid;
    owner_state text;
    session_created_at timestamptz;
    session_expiry timestamptz;
BEGIN
    IF challenge_digest IS NULL OR octet_length(challenge_digest) <> 32
       OR session_digest IS NULL OR octet_length(session_digest) <> 32 THEN
        RETURN;
    END IF;

    -- Lock the one-use challenge before examining the current clock.
    SELECT verified_email_candidate, expires_at, used_at
    INTO candidate_email, challenge_expiry, challenge_used
    FROM genesis.login_challenges
    WHERE challenge_hash = challenge_digest
    FOR UPDATE;

    IF NOT FOUND OR challenge_used IS NOT NULL OR challenge_expiry <= clock_timestamp() THEN
        RETURN;
    END IF;

    -- Serialize creation of the exact verified issuer/subject. A hash collision
    -- only serializes unrelated identities; it never determines their owner.
    PERFORM pg_advisory_xact_lock(hashtextextended('magic-link-email-v1:' || candidate_email, 0));
    IF challenge_expiry <= clock_timestamp() THEN
        RETURN;
    END IF;
    SELECT owner_id INTO verified_owner
    FROM genesis.identities
    WHERE issuer = 'magic-link-email-v1' AND subject = candidate_email;

    IF FOUND THEN
        -- Existing account lock orders issuance with account revocation/deletion
        -- and private archive writes. Recheck after the potentially blocking lock.
        SELECT state INTO owner_state
        FROM genesis.accounts
        WHERE owner_id = verified_owner
        FOR UPDATE;
        IF owner_state IS DISTINCT FROM 'active' OR challenge_expiry <= clock_timestamp() THEN
            RETURN;
        END IF;
    ELSE
        -- A fresh row is locked by this transaction. Never link an old issuer
        -- by email alone, and never return early after creating an account.
        verified_owner := gen_random_uuid();
        INSERT INTO genesis.accounts (owner_id) VALUES (verified_owner);
        INSERT INTO genesis.identities (issuer, subject, owner_id)
        VALUES ('magic-link-email-v1', candidate_email, verified_owner);
    END IF;

    session_created_at := date_trunc('milliseconds', clock_timestamp());
    session_expiry := session_created_at + interval '30 days';
    INSERT INTO genesis.auth_sessions
        (token_hash, owner_id, family_id, expires_at, last_seen_at)
    VALUES (
        session_digest, verified_owner, gen_random_uuid(),
        session_expiry, session_created_at
    );

    UPDATE genesis.login_challenges
    SET used_at = session_created_at
    WHERE challenge_hash = challenge_digest AND used_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'challenge state changed';
    END IF;

    RETURN QUERY SELECT verified_owner, session_expiry;
END;
$$;

GRANT CREATE ON SCHEMA genesis TO genesis_identity_issuer;
ALTER FUNCTION genesis.issue_login_challenge(bytea, text, bytea, bytea)
    OWNER TO genesis_identity_issuer;
ALTER FUNCTION genesis.redeem_login_challenge(bytea, bytea)
    OWNER TO genesis_identity_issuer;
REVOKE CREATE ON SCHEMA genesis FROM genesis_identity_issuer;

REVOKE ALL ON FUNCTION genesis.issue_login_challenge(bytea, text, bytea, bytea) FROM PUBLIC;
REVOKE ALL ON FUNCTION genesis.redeem_login_challenge(bytea, bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.issue_login_challenge(bytea, text, bytea, bytea) TO genesis_auth;
GRANT EXECUTE ON FUNCTION genesis.redeem_login_challenge(bytea, bytea) TO genesis_auth;

COMMIT;
