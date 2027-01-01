-- Separate first-entry verified-result capability, deliberately disabled.
-- No login/membership, public route, raw storage, archive/bearer/lifecycle access.
BEGIN;
CREATE ROLE genesis_prod_entry_api
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_entry_api;
GRANT EXECUTE ON FUNCTION
    genesis.prod_issue_initial_onboarding_challenge(bytea,bytea,bytea,integer),
    genesis.prod_complete_verified_initial_onboarding(bytea,bytea,bytea,integer,bytea,bytea,bytea,integer,bigint,boolean,boolean,bytea),
    genesis.prod_issue_authentication_challenge(bytea,bytea,integer),
    genesis.prod_authentication_credential(bytea,bytea,integer,bytea,bytea),
    genesis.prod_complete_verified_authentication(bytea,bytea,integer,bytea,bytea,bigint,bigint,boolean,boolean,boolean,bytea)
    TO genesis_prod_entry_api;
COMMIT;
