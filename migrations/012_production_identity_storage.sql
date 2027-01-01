-- GENESIS Production Readiness: disabled production identity storage.
-- Alpha migration 011, ordinary auth, all runtime grants/routes stay unchanged.
-- No public enrolment or callable session-issuance function in this migration.
BEGIN;

CREATE ROLE genesis_prod_storage_owner
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE genesis_prod_identity_api
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE genesis_prod_lookup
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE genesis_prod_issuer
    NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;

-- The existing hash is already a primary key; the composite candidate key
-- gives production provenance an independent database owner-bonding FK.
-- Existing rows, privileges and ordinary/Alpha token semantics are unchanged.
ALTER TABLE genesis.auth_sessions
    ADD CONSTRAINT auth_sessions_owner_token_unique UNIQUE (owner_id, token_hash);

CREATE TABLE genesis.prod_user_handles (
    owner_id uuid PRIMARY KEY REFERENCES genesis.accounts(owner_id) ON DELETE RESTRICT,
    user_handle bytea UNIQUE NOT NULL CHECK (octet_length(user_handle) = 32)
);

CREATE TABLE genesis.prod_credentials (
    credential_id bytea PRIMARY KEY CHECK (octet_length(credential_id) BETWEEN 1 AND 1023),
    owner_id uuid NOT NULL REFERENCES genesis.prod_user_handles(owner_id) ON DELETE RESTRICT,
    public_key_cose bytea NOT NULL CHECK (octet_length(public_key_cose) BETWEEN 1 AND 4096),
    algorithm integer NOT NULL CHECK (algorithm IN (-7, -257)),
    sign_count bigint NOT NULL CHECK (sign_count BETWEEN 0 AND 4294967295),
    backup_eligible boolean NOT NULL,
    backup_state boolean NOT NULL CHECK (NOT backup_state OR backup_eligible),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp() CHECK (isfinite(created_at)),
    revoked_at timestamptz CHECK (revoked_at IS NULL OR (isfinite(revoked_at) AND revoked_at >= created_at)),
    UNIQUE (owner_id, credential_id)
);
CREATE INDEX prod_credentials_active_owner_idx ON genesis.prod_credentials(owner_id)
    WHERE revoked_at IS NULL;

-- No self-service signup, recovery or account linking yet. A future narrow,
-- approved onboarding operation can pre-provision one owner and one grant.
-- Test fixtures explicitly seed synthetic grant digests only.
CREATE TABLE genesis.prod_onboarding_grants (
    owner_id uuid PRIMARY KEY REFERENCES genesis.prod_user_handles(owner_id) ON DELETE RESTRICT,
    grant_hash bytea UNIQUE NOT NULL CHECK (octet_length(grant_hash) = 32),
    issued_at timestamptz NOT NULL DEFAULT clock_timestamp() CHECK (isfinite(issued_at)),
    expires_at timestamptz NOT NULL CHECK (isfinite(expires_at)),
    consumed_at timestamptz,
    CHECK (expires_at > issued_at AND expires_at <= issued_at + interval '30 minutes'),
    CHECK (consumed_at IS NULL OR (isfinite(consumed_at) AND consumed_at >= issued_at AND consumed_at < expires_at)),
    UNIQUE (owner_id, grant_hash)
);

-- A marker must reference both the real existing session owner and the
-- immutable credential owner. No association based solely on a caller ID.
CREATE TABLE genesis.prod_session_grants (
    token_hash bytea PRIMARY KEY CHECK (octet_length(token_hash) = 32),
    owner_id uuid NOT NULL,
    credential_id bytea NOT NULL,
    authenticated_at timestamptz NOT NULL DEFAULT clock_timestamp() CHECK (isfinite(authenticated_at)),
    UNIQUE (owner_id, token_hash),
    FOREIGN KEY (owner_id, token_hash) REFERENCES genesis.auth_sessions(owner_id, token_hash)
        ON DELETE CASCADE,
    FOREIGN KEY (owner_id, credential_id) REFERENCES genesis.prod_credentials(owner_id, credential_id)
        ON DELETE RESTRICT
);
CREATE INDEX prod_session_grants_credential_idx ON genesis.prod_session_grants(owner_id, credential_id);

-- Purpose-specific storage shape, not an accepted ceremony. The future
-- transition functions must check current authority, policy, expiry/one-use,
-- verified result, counters, quotas and step-up grants before finalization.
CREATE TABLE genesis.prod_ceremonies (
    challenge_hash bytea PRIMARY KEY CHECK (octet_length(challenge_hash) = 32),
    browser_binding_hash bytea NOT NULL CHECK (octet_length(browser_binding_hash) = 32),
    purpose text NOT NULL CHECK (purpose IN ('authenticate', 'register-onboard', 'register-add', 'stepup')),
    policy_version integer NOT NULL CHECK (policy_version > 0),
    owner_id uuid REFERENCES genesis.prod_user_handles(owner_id) ON DELETE RESTRICT,
    onboarding_grant_hash bytea CHECK (octet_length(onboarding_grant_hash) = 32),
    session_token_hash bytea CHECK (octet_length(session_token_hash) = 32),
    stepup_action text CHECK (stepup_action IN ('add-credential', 'remove-credential', 'revoke-all', 'export', 'delete-account')),
    issued_at timestamptz NOT NULL DEFAULT clock_timestamp() CHECK (isfinite(issued_at)),
    expires_at timestamptz NOT NULL CHECK (isfinite(expires_at)),
    used_at timestamptz,
    attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count BETWEEN 0 AND 5),
    CHECK (expires_at > issued_at AND expires_at <= issued_at + interval '5 minutes'),
    CHECK (used_at IS NULL OR (isfinite(used_at) AND used_at >= issued_at AND used_at < expires_at)),
    CHECK (
        (purpose = 'authenticate' AND owner_id IS NULL AND onboarding_grant_hash IS NULL
            AND session_token_hash IS NULL AND stepup_action IS NULL)
        OR (purpose = 'register-onboard' AND owner_id IS NOT NULL AND onboarding_grant_hash IS NOT NULL
            AND session_token_hash IS NULL AND stepup_action IS NULL)
        OR (purpose = 'register-add' AND owner_id IS NOT NULL AND onboarding_grant_hash IS NULL
            AND session_token_hash IS NOT NULL AND stepup_action IS NOT DISTINCT FROM 'add-credential')
        OR (purpose = 'stepup' AND owner_id IS NOT NULL AND onboarding_grant_hash IS NULL
            AND session_token_hash IS NOT NULL AND stepup_action IS NOT NULL)
    ),
    FOREIGN KEY (owner_id, onboarding_grant_hash) REFERENCES genesis.prod_onboarding_grants(owner_id, grant_hash),
    FOREIGN KEY (owner_id, session_token_hash) REFERENCES genesis.prod_session_grants(owner_id, token_hash)
        ON DELETE CASCADE
);
CREATE INDEX prod_ceremonies_expiry_idx ON genesis.prod_ceremonies(expires_at);

-- Explicit immutability and one-way transitions guard against accidental
-- changes even by a later narrowly authorized function. No raw runtime
-- UPDATE/DELETE grants. Future controlled lifecycle may delete only after
-- explicit product/retention approval and its own tested procedure.
CREATE FUNCTION genesis.prod_preserve_handle_binding() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, genesis, pg_temp
AS $$
BEGIN
    IF NEW.owner_id IS DISTINCT FROM OLD.owner_id OR NEW.user_handle IS DISTINCT FROM OLD.user_handle THEN
        RAISE EXCEPTION 'production user handle binding is immutable' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION genesis.prod_preserve_credential_binding() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, genesis, pg_temp
AS $$
BEGIN
    IF NEW.owner_id IS DISTINCT FROM OLD.owner_id
        OR NEW.credential_id IS DISTINCT FROM OLD.credential_id
        OR NEW.public_key_cose IS DISTINCT FROM OLD.public_key_cose
        OR NEW.algorithm IS DISTINCT FROM OLD.algorithm
        OR NEW.backup_eligible IS DISTINCT FROM OLD.backup_eligible
        OR NEW.created_at IS DISTINCT FROM OLD.created_at
        OR NEW.sign_count < OLD.sign_count
        OR (OLD.revoked_at IS NOT NULL AND (NEW.revoked_at IS DISTINCT FROM OLD.revoked_at
            OR NEW.sign_count IS DISTINCT FROM OLD.sign_count OR NEW.backup_state IS DISTINCT FROM OLD.backup_state))
    THEN
        RAISE EXCEPTION 'production credential binding or state is immutable' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION genesis.prod_preserve_onboarding_grant() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, genesis, pg_temp
AS $$
BEGIN
    IF NEW.owner_id IS DISTINCT FROM OLD.owner_id
        OR NEW.grant_hash IS DISTINCT FROM OLD.grant_hash
        OR NEW.issued_at IS DISTINCT FROM OLD.issued_at
        OR NEW.expires_at IS DISTINCT FROM OLD.expires_at
        OR (OLD.consumed_at IS NOT NULL AND NEW.consumed_at IS DISTINCT FROM OLD.consumed_at)
    THEN
        RAISE EXCEPTION 'production onboarding binding or consumption is immutable' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION genesis.prod_preserve_session_provenance() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, genesis, pg_temp
AS $$
BEGIN
    IF NEW IS DISTINCT FROM OLD THEN
        RAISE EXCEPTION 'production session provenance is immutable' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE FUNCTION genesis.prod_preserve_ceremony_binding() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, genesis, pg_temp
AS $$
BEGIN
    IF NEW.challenge_hash IS DISTINCT FROM OLD.challenge_hash
        OR NEW.browser_binding_hash IS DISTINCT FROM OLD.browser_binding_hash
        OR NEW.purpose IS DISTINCT FROM OLD.purpose
        OR NEW.policy_version IS DISTINCT FROM OLD.policy_version
        OR NEW.owner_id IS DISTINCT FROM OLD.owner_id
        OR NEW.onboarding_grant_hash IS DISTINCT FROM OLD.onboarding_grant_hash
        OR NEW.session_token_hash IS DISTINCT FROM OLD.session_token_hash
        OR NEW.stepup_action IS DISTINCT FROM OLD.stepup_action
        OR NEW.issued_at IS DISTINCT FROM OLD.issued_at
        OR NEW.expires_at IS DISTINCT FROM OLD.expires_at
        OR NEW.attempt_count < OLD.attempt_count
        OR (OLD.used_at IS NOT NULL AND (NEW.used_at IS DISTINCT FROM OLD.used_at
            OR NEW.attempt_count IS DISTINCT FROM OLD.attempt_count))
    THEN
        RAISE EXCEPTION 'production ceremony binding or state is immutable' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER prod_user_handle_immutable BEFORE UPDATE ON genesis.prod_user_handles
    FOR EACH ROW EXECUTE FUNCTION genesis.prod_preserve_handle_binding();
CREATE TRIGGER prod_credential_immutable BEFORE UPDATE ON genesis.prod_credentials
    FOR EACH ROW EXECUTE FUNCTION genesis.prod_preserve_credential_binding();
CREATE TRIGGER prod_onboarding_immutable BEFORE UPDATE ON genesis.prod_onboarding_grants
    FOR EACH ROW EXECUTE FUNCTION genesis.prod_preserve_onboarding_grant();
CREATE TRIGGER prod_session_provenance_immutable BEFORE UPDATE ON genesis.prod_session_grants
    FOR EACH ROW EXECUTE FUNCTION genesis.prod_preserve_session_provenance();
CREATE TRIGGER prod_ceremony_immutable BEFORE UPDATE ON genesis.prod_ceremonies
    FOR EACH ROW EXECUTE FUNCTION genesis.prod_preserve_ceremony_binding();

-- Dedicated non-login storage owner. Trigger procedures are invoker
-- functions, not SECURITY DEFINER identity authority. Create privileges are
-- temporary, needed only to transfer ownership; no member/runtime grants.
GRANT USAGE, CREATE ON SCHEMA genesis TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_user_handles OWNER TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_credentials OWNER TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_onboarding_grants OWNER TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_session_grants OWNER TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_ceremonies OWNER TO genesis_prod_storage_owner;
ALTER FUNCTION genesis.prod_preserve_handle_binding() OWNER TO genesis_prod_storage_owner;
ALTER FUNCTION genesis.prod_preserve_credential_binding() OWNER TO genesis_prod_storage_owner;
ALTER FUNCTION genesis.prod_preserve_onboarding_grant() OWNER TO genesis_prod_storage_owner;
ALTER FUNCTION genesis.prod_preserve_session_provenance() OWNER TO genesis_prod_storage_owner;
ALTER FUNCTION genesis.prod_preserve_ceremony_binding() OWNER TO genesis_prod_storage_owner;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_storage_owner;
REVOKE ALL ON genesis.prod_user_handles, genesis.prod_credentials, genesis.prod_onboarding_grants,
    genesis.prod_session_grants, genesis.prod_ceremonies FROM PUBLIC, genesis_app, genesis_auth, genesis_alpha_auth,
    genesis_prod_identity_api, genesis_prod_lookup, genesis_prod_issuer;
REVOKE ALL ON FUNCTION genesis.prod_preserve_handle_binding(),
    genesis.prod_preserve_credential_binding(), genesis.prod_preserve_onboarding_grant(),
    genesis.prod_preserve_session_provenance(), genesis.prod_preserve_ceremony_binding() FROM PUBLIC,
    genesis_app, genesis_auth, genesis_alpha_auth, genesis_prod_identity_api, genesis_prod_lookup, genesis_prod_issuer;

-- The lookup, issuer and API roles are deliberately unused/no-member in this
-- storage slice. No EXECUTE or raw table privilege and no public/new route.
COMMIT;
