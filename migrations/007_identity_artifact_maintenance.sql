-- No scheduling, no account, text or session-token deletion. This capability
-- only removes old, already unusable login challenges and dormant rate keys.
BEGIN;

CREATE ROLE genesis_identity_maintenance
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE genesis_identity_cleanup
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;

GRANT USAGE ON SCHEMA genesis TO genesis_identity_maintenance, genesis_identity_cleanup;
GRANT SELECT (challenge_hash, expires_at), DELETE
    ON genesis.login_challenges TO genesis_identity_cleanup;
GRANT SELECT (key_kind, key_digest, window_started_at), DELETE
    ON genesis.login_rate_limits TO genesis_identity_cleanup;
-- PostgreSQL row locking requires UPDATE privilege on at least one column.
-- Grant it only to the non-login function owner, never the calling runtime.
GRANT UPDATE (expires_at) ON genesis.login_challenges TO genesis_identity_cleanup;
GRANT UPDATE (window_started_at) ON genesis.login_rate_limits TO genesis_identity_cleanup;

CREATE INDEX login_challenges_expiry_idx
    ON genesis.login_challenges (expires_at, challenge_hash);
CREATE INDEX login_rate_limits_age_idx
    ON genesis.login_rate_limits (window_started_at, key_kind, key_digest);

CREATE FUNCTION genesis.prune_expired_login_artifacts()
RETURNS TABLE (deleted_challenges bigint, deleted_rate_keys bigint)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, genesis, pg_temp
AS $$
DECLARE
    cleanup_time timestamptz := clock_timestamp();
    challenge_cutoff timestamptz := cleanup_time - interval '1 hour';
    rate_key_cutoff timestamptz := cleanup_time - interval '24 hours';
BEGIN
    -- Fixed, conservative laboratory retention limits. Neither a runtime
    -- caller nor an external clock can shorten them or increase the batch.
    -- Locked rows are skipped rather than blocking a login or another worker.
    WITH expired AS (
        SELECT challenge_hash
        FROM genesis.login_challenges
        WHERE expires_at < challenge_cutoff
        ORDER BY expires_at, challenge_hash
        LIMIT 128
        FOR UPDATE SKIP LOCKED
    )
    DELETE FROM genesis.login_challenges AS challenge
    USING expired
    WHERE challenge.challenge_hash = expired.challenge_hash
      AND challenge.expires_at < challenge_cutoff;
    GET DIAGNOSTICS deleted_challenges = ROW_COUNT;

    WITH dormant AS (
        SELECT key_kind, key_digest
        FROM genesis.login_rate_limits
        WHERE window_started_at < rate_key_cutoff
        ORDER BY window_started_at, key_kind, key_digest
        LIMIT 128
        FOR UPDATE SKIP LOCKED
    )
    DELETE FROM genesis.login_rate_limits AS bucket
    USING dormant
    WHERE bucket.key_kind = dormant.key_kind
      AND bucket.key_digest = dormant.key_digest
      AND bucket.window_started_at < rate_key_cutoff;
    GET DIAGNOSTICS deleted_rate_keys = ROW_COUNT;

    RETURN NEXT;
END;
$$;

GRANT CREATE ON SCHEMA genesis TO genesis_identity_cleanup;
ALTER FUNCTION genesis.prune_expired_login_artifacts() OWNER TO genesis_identity_cleanup;
REVOKE CREATE ON SCHEMA genesis FROM genesis_identity_cleanup;

REVOKE ALL ON FUNCTION genesis.prune_expired_login_artifacts() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prune_expired_login_artifacts()
    TO genesis_identity_maintenance;

COMMIT;
