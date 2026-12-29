-- Narrow verified identity lookup with the effective server deadline.
-- Existing immutable rows and token privileges remain unchanged.
BEGIN;

CREATE FUNCTION genesis.authenticate_session(token_digest bytea)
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
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_token_check;
ALTER FUNCTION genesis.authenticate_session(bytea) OWNER TO genesis_token_check;
REVOKE CREATE ON SCHEMA genesis FROM genesis_token_check;
REVOKE ALL ON FUNCTION genesis.authenticate_session(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.authenticate_session(bytea) TO genesis_auth;

-- Preserve the prior scalar capability while sharing the authoritative check.
CREATE OR REPLACE FUNCTION genesis.authenticate_token(token_digest bytea)
RETURNS uuid
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
    SELECT account_id FROM genesis.authenticate_session(token_digest)
$$;

COMMIT;
