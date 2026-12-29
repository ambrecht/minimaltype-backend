-- Transfer only the two existing privileged identity functions to dedicated,
-- non-login principals. The historical migration remains unchanged.
-- Requires a controlled migration role; never run it on real data without release approval.
BEGIN;

CREATE ROLE genesis_token_check
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE genesis_token_revoke
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;

GRANT USAGE ON SCHEMA genesis TO genesis_token_check, genesis_token_revoke;

-- Validation only needs the credential lookup, owner scope and expiry columns.
GRANT SELECT (token_hash, owner_id, revoked_at, expires_at, last_seen_at)
    ON genesis.auth_sessions TO genesis_token_check;
GRANT EXECUTE ON FUNCTION genesis.current_owner() TO genesis_token_check;

-- Revocation only reads the token identity and marks the token revoked.
GRANT SELECT (token_hash, owner_id, revoked_at)
    ON genesis.auth_sessions TO genesis_token_revoke;
GRANT UPDATE (revoked_at)
    ON genesis.auth_sessions TO genesis_token_revoke;

-- SELECT FOR UPDATE requires UPDATE privilege on at least one column.
-- The dedicated UPDATE policy permits the lock but disallows any changed row.
-- No account data besides owner_id is readable by this role.
GRANT SELECT (owner_id) ON genesis.accounts TO genesis_token_revoke;
GRANT UPDATE (sync_seq) ON genesis.accounts TO genesis_token_revoke;

CREATE POLICY identity_revocation_account_lookup ON genesis.accounts
    FOR SELECT TO genesis_token_revoke
    USING (true);
CREATE POLICY identity_revocation_account_lock ON genesis.accounts
    FOR UPDATE TO genesis_token_revoke
    USING (true)
    WITH CHECK (false);

-- Function ownership, not a bypass grant. CREATE is needed only for the
-- ownership transfer; neither definer may create new schema objects afterward.
GRANT CREATE ON SCHEMA genesis TO genesis_token_check, genesis_token_revoke;
ALTER FUNCTION genesis.context_token_valid(bytea) OWNER TO genesis_token_check;
ALTER FUNCTION genesis.revoke_token(bytea) OWNER TO genesis_token_revoke;
REVOKE CREATE ON SCHEMA genesis FROM genesis_token_check, genesis_token_revoke;

-- All relations/functions in the historical bodies are schema qualified.
-- Explicit pg_temp last prevents temporary schema lookup from taking precedence.
ALTER FUNCTION genesis.context_token_valid(bytea)
    SET search_path = pg_catalog, genesis, pg_temp;
ALTER FUNCTION genesis.revoke_token(bytea)
    SET search_path = pg_catalog, genesis, pg_temp;

REVOKE ALL ON FUNCTION genesis.context_token_valid(bytea) FROM PUBLIC;
REVOKE ALL ON FUNCTION genesis.revoke_token(bytea) FROM PUBLIC;

-- Existing application/auth grants remain the only runtime entry points.
GRANT EXECUTE ON FUNCTION genesis.context_token_valid(bytea) TO genesis_app;
GRANT EXECUTE ON FUNCTION genesis.revoke_token(bytea) TO genesis_auth;

COMMENT ON FUNCTION genesis.context_token_valid(bytea) IS
    'Read-only credential recheck for the transaction owner; dedicated non-login definer.';
COMMENT ON FUNCTION genesis.revoke_token(bytea) IS
    'Revocation under the owner row lock; dedicated non-login definer with narrow column grants.';

COMMIT;
