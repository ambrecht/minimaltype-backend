-- Production bearer namespace: no public endpoint or runtime membership.
-- Historically the ordinary verifier also accepts legitimate Alpha sessions;
-- retain that compatibility while fully excluding production provenance.
BEGIN;
GRANT SELECT (token_hash) ON genesis.prod_session_grants
    TO genesis_token_check, genesis_token_revoke;

CREATE OR REPLACE FUNCTION genesis.authenticate_session(token_digest bytea)
RETURNS TABLE (account_id uuid, session_expires_at timestamptz)
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT session.owner_id,
           LEAST(session.expires_at, genesis.p0_session_deadline(session.last_seen_at))
    FROM genesis.auth_sessions AS session
    JOIN genesis.accounts AS account ON account.owner_id = session.owner_id
    WHERE session.token_hash = token_digest
      AND session.revoked_at IS NULL
      AND session.expires_at > clock_timestamp()
      AND genesis.p0_session_deadline(session.last_seen_at) > clock_timestamp()
      AND account.state = 'active'
      AND NOT EXISTS (
          SELECT 1 FROM genesis.prod_session_grants AS production
          WHERE production.token_hash = session.token_hash)
$$;

CREATE OR REPLACE FUNCTION genesis.context_token_valid(p_hash bytea)
RETURNS boolean
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT EXISTS (
        SELECT 1 FROM genesis.auth_sessions AS session
        WHERE session.token_hash = p_hash
          AND session.owner_id = genesis.current_owner()
          AND session.revoked_at IS NULL
          AND session.expires_at > clock_timestamp()
          AND genesis.p0_session_deadline(session.last_seen_at) > clock_timestamp()
          AND NOT EXISTS (
              SELECT 1 FROM genesis.prod_session_grants AS production
              WHERE production.token_hash = session.token_hash)
    )
$$;

CREATE OR REPLACE FUNCTION genesis.revoke_token(p_hash bytea) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    selected_owner uuid;
    count_rows integer;
BEGIN
    SELECT session.owner_id INTO selected_owner
    FROM genesis.auth_sessions AS session
    WHERE session.token_hash = p_hash
      AND NOT EXISTS (SELECT 1 FROM genesis.prod_session_grants AS production
                      WHERE production.token_hash = session.token_hash);
    IF selected_owner IS NULL THEN RETURN false; END IF;
    PERFORM 1 FROM genesis.accounts WHERE owner_id = selected_owner FOR UPDATE;
    UPDATE genesis.auth_sessions AS session SET revoked_at = clock_timestamp()
    WHERE session.token_hash = p_hash AND session.owner_id = selected_owner
      AND session.revoked_at IS NULL
      AND NOT EXISTS (SELECT 1 FROM genesis.prod_session_grants AS production
                      WHERE production.token_hash = session.token_hash);
    GET DIAGNOSTICS count_rows = ROW_COUNT;
    RETURN count_rows = 1;
END;
$$;

CREATE ROLE genesis_prod_context_api
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE genesis_prod_revoker
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_lookup, genesis_prod_context_api, genesis_prod_revoker;

GRANT SELECT (token_hash, owner_id, revoked_at, expires_at, last_seen_at)
    ON genesis.auth_sessions TO genesis_prod_lookup;
GRANT SELECT (token_hash, owner_id, credential_id) ON genesis.prod_session_grants TO genesis_prod_lookup;
GRANT SELECT (owner_id, credential_id, revoked_at) ON genesis.prod_credentials TO genesis_prod_lookup;
GRANT SELECT (token_hash) ON genesis.alpha_session_grants TO genesis_prod_lookup, genesis_prod_revoker;
GRANT SELECT (owner_id, state) ON genesis.accounts TO genesis_prod_lookup;
CREATE POLICY prod_lookup_account_lookup ON genesis.accounts
    FOR SELECT TO genesis_prod_lookup USING (true);
GRANT EXECUTE ON FUNCTION genesis.current_owner(), genesis.p0_session_deadline(timestamptz)
    TO genesis_prod_lookup;

CREATE FUNCTION genesis.prod_authenticate_session(token_digest bytea)
RETURNS TABLE (account_id uuid, session_expires_at timestamptz)
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT session.owner_id,
           LEAST(session.expires_at, genesis.p0_session_deadline(session.last_seen_at))
    FROM genesis.auth_sessions AS session
    JOIN genesis.prod_session_grants AS production
      ON production.token_hash = session.token_hash AND production.owner_id = session.owner_id
    JOIN genesis.prod_credentials AS credential
      ON credential.owner_id = production.owner_id AND credential.credential_id = production.credential_id
    JOIN genesis.accounts AS account ON account.owner_id = session.owner_id
    WHERE session.token_hash = token_digest
      AND session.revoked_at IS NULL
      AND session.expires_at > clock_timestamp()
      AND genesis.p0_session_deadline(session.last_seen_at) > clock_timestamp()
      AND credential.revoked_at IS NULL
      AND account.state = 'active'
      AND NOT EXISTS (SELECT 1 FROM genesis.alpha_session_grants AS alpha
                      WHERE alpha.token_hash = session.token_hash)
$$;

-- The caller's transaction-local owner is necessary but never sufficient.
CREATE FUNCTION genesis.prod_context_token_valid(token_digest bytea) RETURNS boolean
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT EXISTS (SELECT 1 FROM genesis.prod_authenticate_session(token_digest)
                   WHERE account_id = genesis.current_owner())
$$;

GRANT SELECT (token_hash, owner_id, revoked_at), UPDATE (revoked_at)
    ON genesis.auth_sessions TO genesis_prod_revoker;
GRANT SELECT (token_hash, owner_id) ON genesis.prod_session_grants TO genesis_prod_revoker;
GRANT SELECT (owner_id), UPDATE (sync_seq) ON genesis.accounts TO genesis_prod_revoker;
CREATE POLICY prod_revoker_account_lookup ON genesis.accounts
    FOR SELECT TO genesis_prod_revoker USING (true);
CREATE POLICY prod_revoker_account_lock ON genesis.accounts
    FOR UPDATE TO genesis_prod_revoker USING (true) WITH CHECK (false);

-- Targeted authority reduction is permissible even if the session has expired
-- or its credential/account is inactive. This cannot authenticate anybody.
-- A malformed dual marker is denied in both lanes, with operator repair separate.
CREATE FUNCTION genesis.prod_revoke_session(expected_owner uuid, token_digest bytea) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    count_rows integer;
BEGIN
    IF expected_owner IS NULL OR token_digest IS NULL THEN RETURN false; END IF;
    IF NOT EXISTS (
        SELECT 1 FROM genesis.prod_session_grants AS production
        WHERE production.token_hash = token_digest AND production.owner_id = expected_owner
          AND NOT EXISTS (SELECT 1 FROM genesis.alpha_session_grants AS alpha
                          WHERE alpha.token_hash = production.token_hash)
    ) THEN RETURN false; END IF;
    PERFORM 1 FROM genesis.accounts WHERE owner_id = expected_owner FOR UPDATE;
    IF NOT FOUND THEN RETURN false; END IF;
    UPDATE genesis.auth_sessions AS session SET revoked_at = clock_timestamp()
    WHERE session.token_hash = token_digest AND session.owner_id = expected_owner
      AND session.revoked_at IS NULL
      AND EXISTS (SELECT 1 FROM genesis.prod_session_grants AS production
                  WHERE production.token_hash = session.token_hash AND production.owner_id = expected_owner)
      AND NOT EXISTS (SELECT 1 FROM genesis.alpha_session_grants AS alpha
                      WHERE alpha.token_hash = session.token_hash);
    GET DIAGNOSTICS count_rows = ROW_COUNT;
    RETURN count_rows = 1;
END;
$$;

GRANT CREATE ON SCHEMA genesis TO genesis_prod_lookup, genesis_prod_revoker;
ALTER FUNCTION genesis.prod_authenticate_session(bytea) OWNER TO genesis_prod_lookup;
ALTER FUNCTION genesis.prod_context_token_valid(bytea) OWNER TO genesis_prod_lookup;
ALTER FUNCTION genesis.prod_revoke_session(uuid,bytea) OWNER TO genesis_prod_revoker;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_lookup, genesis_prod_revoker;
REVOKE ALL ON FUNCTION genesis.prod_authenticate_session(bytea),
    genesis.prod_context_token_valid(bytea), genesis.prod_revoke_session(uuid,bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_authenticate_session(bytea),
    genesis.prod_revoke_session(uuid,bytea) TO genesis_prod_identity_api;
GRANT EXECUTE ON FUNCTION genesis.prod_context_token_valid(bytea) TO genesis_prod_context_api;
COMMIT;
