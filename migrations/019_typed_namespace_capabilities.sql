-- Exact typed namespace revalidation and narrow production bearer capability.
-- No login role or membership; no public production HTTP runtime.
BEGIN;

-- Preserve historical generic ordinary lookup/context semantics, including
-- true Alpha tokens. The typed HostedAlpha path independently rechecks its
-- singleton and issuance marker instead of relying on legacy compatibility.
GRANT EXECUTE ON FUNCTION genesis.current_owner(),genesis.context_token_valid(bytea)
    TO genesis_alpha_issuer;
CREATE FUNCTION genesis.alpha_context_token_valid(p_hash bytea) RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp
AS $$
    SELECT coalesce(
        genesis.context_token_valid(p_hash)
        AND genesis.current_owner()=genesis.alpha_owner_id()
        AND EXISTS(SELECT 1 FROM genesis.alpha_session_grants AS alpha WHERE alpha.token_hash=p_hash),
        false)
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_alpha_issuer;
ALTER FUNCTION genesis.alpha_context_token_valid(bytea) OWNER TO genesis_alpha_issuer;
REVOKE CREATE ON SCHEMA genesis FROM genesis_alpha_issuer;
REVOKE ALL ON FUNCTION genesis.alpha_context_token_valid(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.alpha_context_token_valid(bytea) TO genesis_app;

-- Future archive transport must not receive the broad identity-verifier
-- group with onboarding, issuance, step-up and credential lifecycle powers.
-- Bearer gate exposes only exact production lookup and targeted reduction.
CREATE ROLE genesis_prod_bearer_api
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_bearer_api;
GRANT EXECUTE ON FUNCTION genesis.prod_authenticate_session(bytea),
    genesis.prod_revoke_session(uuid,bytea) TO genesis_prod_bearer_api;
COMMIT;
