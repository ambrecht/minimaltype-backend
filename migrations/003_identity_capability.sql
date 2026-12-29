-- No default identity and no raw token storage. This migration is test-only until deployment acceptance.
BEGIN;
CREATE FUNCTION genesis.context_token_valid(p_hash bytea) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis AS $$
 SELECT EXISTS(SELECT 1 FROM genesis.auth_sessions s WHERE s.token_hash=p_hash AND s.owner_id=genesis.current_owner()
    AND s.revoked_at IS NULL AND s.expires_at>clock_timestamp() AND s.last_seen_at>clock_timestamp()-interval '7 days')
$$;
REVOKE ALL ON FUNCTION genesis.context_token_valid(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.context_token_valid(bytea) TO genesis_app;
-- Revocation and private writes use the same per-owner lock order.
CREATE FUNCTION genesis.revoke_token(p_hash bytea) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis AS $$
DECLARE owner uuid; count_rows integer;
BEGIN
 SELECT owner_id INTO owner FROM genesis.auth_sessions WHERE token_hash=p_hash;
 IF owner IS NULL THEN RETURN false; END IF;
 PERFORM 1 FROM genesis.accounts WHERE owner_id=owner FOR UPDATE;
 UPDATE genesis.auth_sessions SET revoked_at=clock_timestamp() WHERE token_hash=p_hash AND owner_id=owner AND revoked_at IS NULL;
 GET DIAGNOSTICS count_rows=ROW_COUNT;
 RETURN count_rows=1;
END $$;
REVOKE ALL ON FUNCTION genesis.revoke_token(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.revoke_token(bytea) TO genesis_auth;
REVOKE UPDATE(revoked_at) ON genesis.auth_sessions FROM genesis_auth;
COMMIT;
