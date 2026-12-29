-- P0 fixed non-renewable session lifetime; no existing credential is extended
-- or changed. Replace functions in place to retain the proven owner and grants.
BEGIN;

CREATE FUNCTION genesis.p0_session_deadline(last_seen timestamptz)
RETURNS timestamptz
LANGUAGE sql STABLE STRICT
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT last_seen + interval '168 hours'
$$;
REVOKE ALL ON FUNCTION genesis.p0_session_deadline(timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.p0_session_deadline(timestamptz)
    TO genesis_token_check, genesis_identity_issuer;

-- A fixed elapsed duration avoids daylight-saving-dependent calendar days.
-- Existing legacy rows keep their stored expiry; the earlier of that expiry
-- and the fixed deadline always controls both initial and transactional checks.
CREATE OR REPLACE FUNCTION genesis.context_token_valid(p_hash bytea)
RETURNS boolean
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM genesis.auth_sessions AS session
        WHERE session.token_hash = p_hash
          AND session.owner_id = genesis.current_owner()
          AND session.revoked_at IS NULL
          AND session.expires_at > clock_timestamp()
          AND genesis.p0_session_deadline(session.last_seen_at) > clock_timestamp()
    )
$$;

CREATE OR REPLACE FUNCTION genesis.authenticate_token(token_digest bytea) RETURNS uuid
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT session.owner_id
    FROM genesis.auth_sessions AS session
    JOIN genesis.accounts AS account ON account.owner_id = session.owner_id
    WHERE session.token_hash = token_digest
      AND session.revoked_at IS NULL
      AND session.expires_at > clock_timestamp()
      AND genesis.p0_session_deadline(session.last_seen_at) > clock_timestamp()
      AND account.state = 'active'
$$;

-- Preserve the actual issuance instant even after lock waits; now() would
-- report the earlier transaction start. Only the non-login issuer may insert it.
GRANT INSERT (created_at) ON genesis.auth_sessions TO genesis_identity_issuer;

CREATE OR REPLACE FUNCTION genesis.redeem_login_challenge(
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
    -- P0 has no touch/refresh: issue the effective fixed deadline itself.
    session_expiry := genesis.p0_session_deadline(session_created_at);
    INSERT INTO genesis.auth_sessions
        (token_hash, owner_id, family_id, created_at, expires_at, last_seen_at)
    VALUES (
        session_digest, verified_owner, gen_random_uuid(),
        session_created_at, session_expiry, session_created_at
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


COMMIT;
