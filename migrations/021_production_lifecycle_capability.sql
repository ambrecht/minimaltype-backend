-- Separate narrow verified-result lifecycle capability. Existing entry,
-- bearer, archive, Alpha and ordinary roles gain no privilege.
BEGIN;
CREATE ROLE genesis_prod_lifecycle_api
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_lifecycle_api;
GRANT EXECUTE ON FUNCTION
    genesis.prod_issue_stepup_challenge(bytea,bytea,bytea,integer,text,bytea),
    genesis.prod_stepup_credential(bytea,bytea,bytea,integer,text,bytea,bytea,bytea),
    genesis.prod_complete_verified_stepup(bytea,bytea,bytea,integer,text,bytea,bytea,bytea,bigint,bigint,boolean,boolean,boolean,boolean,bytea),
    genesis.prod_issue_add_registration_challenge(bytea,bytea,bytea,bytea,integer),
    genesis.prod_complete_verified_add_registration(bytea,bytea,bytea,bytea,integer,bytea,bytea,bytea,integer,bigint,boolean,boolean,boolean),
    genesis.prod_remove_credential(bytea,bytea,bytea,bytea),
    genesis.prod_revoke_all_sessions(bytea,bytea,bytea)
    TO genesis_prod_lifecycle_api;
COMMIT;
