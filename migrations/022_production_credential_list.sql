-- Minimal current-production-session credential selection metadata.
-- No public key, token, userHandle, foreign selector, label or guessed last-use.
BEGIN;
CREATE ROLE genesis_prod_credential_list_reader
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_credential_list_reader;
GRANT SELECT (owner_id,credential_id,created_at,revoked_at) ON genesis.prod_credentials TO genesis_prod_credential_list_reader;
GRANT SELECT (owner_id,token_hash,credential_id) ON genesis.prod_session_grants TO genesis_prod_credential_list_reader;
GRANT EXECUTE ON FUNCTION genesis.prod_authenticate_session(bytea),genesis.prod_lock_active_owner(uuid)
    TO genesis_prod_credential_list_reader;
CREATE FUNCTION genesis.prod_list_active_credentials(current_token_digest bytea)
RETURNS TABLE(credential_id bytea,created_at timestamptz,current_key boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
DECLARE
    selected_owner uuid;
BEGIN
    IF current_token_digest IS NULL OR octet_length(current_token_digest)<>32
       OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
    THEN RETURN; END IF;
    SELECT active.account_id INTO selected_owner FROM genesis.prod_authenticate_session(current_token_digest) active;
    IF NOT FOUND THEN RETURN; END IF;
    IF NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN; END IF;
    RETURN QUERY
        SELECT credential.credential_id,credential.created_at,
               credential.credential_id=marker.credential_id
          FROM genesis.prod_authenticate_session(current_token_digest) active
          JOIN genesis.prod_session_grants marker ON marker.owner_id=active.account_id AND marker.token_hash=current_token_digest
          JOIN genesis.prod_credentials credential ON credential.owner_id=active.account_id
         WHERE active.account_id=selected_owner AND credential.revoked_at IS NULL
         ORDER BY credential.created_at,credential.credential_id LIMIT 101;
END;
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_credential_list_reader;
ALTER FUNCTION genesis.prod_list_active_credentials(bytea) OWNER TO genesis_prod_credential_list_reader;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_credential_list_reader;
REVOKE ALL ON FUNCTION genesis.prod_list_active_credentials(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_list_active_credentials(bytea) TO genesis_prod_lifecycle_api;
COMMIT;
