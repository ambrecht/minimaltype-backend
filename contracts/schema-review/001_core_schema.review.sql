-- REVIEW ONLY: not executed. Fresh isolated empty PG17 DB; migration runner owns roles/schema.
-- Pre-provision distinct NOLOGIN group roles genesis_app and genesis_auth, plus separate non-owner runtime logins.
-- Neither runtime role is superuser, member of owner role, or BYPASSRLS. No production deployment/migration.
BEGIN;
CREATE SCHEMA genesis;
REVOKE ALL ON SCHEMA genesis FROM PUBLIC;
GRANT USAGE ON SCHEMA genesis TO genesis_app, genesis_auth;
CREATE TABLE genesis.accounts (
  owner_id uuid PRIMARY KEY,
  state text NOT NULL DEFAULT 'active' CHECK(state IN ('active','deleting')),
  sync_seq bigint NOT NULL DEFAULT 0 CHECK(sync_seq>=0),
  sync_epoch uuid NOT NULL DEFAULT gen_random_uuid(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE genesis.identities (
  issuer text NOT NULL, subject text NOT NULL,
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE,
  PRIMARY KEY(issuer,subject)
);
CREATE TABLE genesis.login_challenges (
  challenge_hash bytea PRIMARY KEY CHECK(octet_length(challenge_hash)=32),
  verified_email_candidate text NOT NULL, expires_at timestamptz NOT NULL, used_at timestamptz
);
CREATE TABLE genesis.auth_sessions (
  token_hash bytea PRIMARY KEY CHECK(octet_length(token_hash)=32),
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE,
  family_id uuid NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL, last_seen_at timestamptz NOT NULL, revoked_at timestamptz
);
CREATE INDEX auth_owner_idx ON genesis.auth_sessions(owner_id);
CREATE TABLE genesis.originals (
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE,
  session_id uuid NOT NULL, schema_version integer NOT NULL CHECK(schema_version=1),
  started_at timestamptz, completed_at timestamptz NOT NULL,
  archived_at timestamptz NOT NULL DEFAULT now(),
  original_utf8 bytea NOT NULL CHECK(octet_length(original_utf8) BETWEEN 1 AND 6000000),
  utf16_units integer NOT NULL CHECK(utf16_units BETWEEN 1 AND 2000000),
  original_sha256 bytea GENERATED ALWAYS AS (sha256(original_utf8)) STORED,
  PRIMARY KEY(owner_id,session_id),
  CHECK(started_at IS NULL OR started_at<=completed_at)
);
CREATE INDEX original_history_idx ON genesis.originals(owner_id,completed_at DESC,session_id DESC);
-- Search projection derived from strict validated UTF-8 by service. NUL replaced only in projection.
-- Never read this column as original; independent consistency audit and integration tests outstanding.
CREATE TABLE genesis.search_projection (
  owner_id uuid NOT NULL, session_id uuid NOT NULL, projection_version integer NOT NULL CHECK(projection_version>0),
  text_for_search text NOT NULL,
  PRIMARY KEY(owner_id,session_id), FOREIGN KEY(owner_id,session_id) REFERENCES genesis.originals ON DELETE CASCADE
);
CREATE INDEX search_projection_idx ON genesis.search_projection USING gin(to_tsvector('simple'::regconfig,text_for_search));
CREATE TABLE genesis.session_state (
  owner_id uuid NOT NULL, session_id uuid NOT NULL, revision bigint NOT NULL CHECK(revision>0),
  trashed_at timestamptz, title text, tags text[] NOT NULL DEFAULT '{}',
  status text NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','in_progress','revised','final')),
  metadata_version integer NOT NULL DEFAULT 1 CHECK(metadata_version>0), extensions jsonb NOT NULL DEFAULT '{}' CHECK(jsonb_typeof(extensions)='object'),
  PRIMARY KEY(owner_id,session_id), FOREIGN KEY(owner_id,session_id) REFERENCES genesis.originals ON DELETE CASCADE,
  CHECK(title IS NULL OR char_length(title)<=1000), CHECK(cardinality(tags)<=100)
);
CREATE TABLE genesis.refine_revisions (
  owner_id uuid NOT NULL, session_id uuid NOT NULL, revision_id uuid NOT NULL,
  parent_revision_id uuid, body_utf8 bytea NOT NULL CHECK(octet_length(body_utf8)<=6000000),
  utf16_units integer NOT NULL CHECK(utf16_units BETWEEN 0 AND 2000000),
  body_sha256 bytea GENERATED ALWAYS AS (sha256(body_utf8)) STORED,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(owner_id,session_id,revision_id), FOREIGN KEY(owner_id,session_id) REFERENCES genesis.originals ON DELETE CASCADE,
  FOREIGN KEY(owner_id,session_id,parent_revision_id) REFERENCES genesis.refine_revisions,
  CHECK(parent_revision_id IS DISTINCT FROM revision_id)
);
CREATE INDEX refine_parent_idx ON genesis.refine_revisions(owner_id,session_id,parent_revision_id);
-- Working drafts stay local in P0/P1. Explicit saved revisions sync; future collaborative working drafts are separate table/module.
CREATE TABLE genesis.session_links (
  owner_id uuid NOT NULL, source_id uuid NOT NULL, target_id uuid NOT NULL, kind text NOT NULL,
  PRIMARY KEY(owner_id,source_id,target_id,kind), FOREIGN KEY(owner_id,source_id) REFERENCES genesis.originals ON DELETE CASCADE,
  FOREIGN KEY(owner_id,target_id) REFERENCES genesis.originals ON DELETE CASCADE, CHECK(source_id<>target_id)
);
CREATE TABLE genesis.operation_receipts (
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE,
  operation_id uuid NOT NULL, kind text NOT NULL, session_id uuid NOT NULL,
  request_sha256 bytea NOT NULL CHECK(octet_length(request_sha256)=32),
  change_seq bigint NOT NULL CHECK(change_seq>0), receipt jsonb NOT NULL CHECK(jsonb_typeof(receipt)='object'),
  committed_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(owner_id,operation_id)
  -- No direct FK to original: receipt must survive trash; on purge controlled maintenance removes manuscript digests and historical receipt.
  -- Purge check precedes receipt return; session tombstones and pending operation invalidation needed in maintenance DDL.
);
CREATE INDEX receipt_session_idx ON genesis.operation_receipts(owner_id,session_id);
CREATE TABLE genesis.changes (
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE, seq bigint NOT NULL CHECK(seq>0),
  kind text NOT NULL CHECK(kind IN ('archived','metadata','trashed','restored','refined','linked','purged')),
  session_id uuid NOT NULL, revision_id uuid, resource_revision bigint NOT NULL CHECK(resource_revision>0),
  created_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(owner_id,seq)
);
CREATE TABLE genesis.purged_sessions (
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE, session_id uuid NOT NULL,
  purged_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(owner_id,session_id)
);
CREATE TABLE genesis.purged_operations (
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE, operation_id uuid NOT NULL,
  purged_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(owner_id,operation_id)
);
CREATE TABLE genesis.legacy_map (
  source_system text NOT NULL, source_owner text NOT NULL, resource_kind text NOT NULL, legacy_id bigint NOT NULL,
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE, cloud_id uuid NOT NULL,
  PRIMARY KEY(source_system,source_owner,resource_kind,legacy_id), UNIQUE(owner_id,resource_kind,cloud_id)
  -- import role only; verify typed FK in later resource-specific ledger or separate tables before enabling importer.
);
CREATE TABLE genesis.entitlements (
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE,
  entitlement text NOT NULL CHECK(entitlement IN ('cloud_sync','live_publish')),
  valid_until timestamptz NOT NULL, PRIMARY KEY(owner_id,entitlement)
);
CREATE TABLE genesis.sync_snapshots (
  owner_id uuid NOT NULL REFERENCES genesis.accounts ON DELETE CASCADE,
  snapshot_id uuid NOT NULL, epoch uuid NOT NULL, high_water bigint NOT NULL CHECK(high_water>=0),
  created_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz NOT NULL,
  PRIMARY KEY(owner_id,snapshot_id)
);
CREATE TABLE genesis.sync_snapshot_items (
  owner_id uuid NOT NULL, snapshot_id uuid NOT NULL, ordinal bigint NOT NULL CHECK(ordinal>=0), session_id uuid NOT NULL,
  state_at_snapshot jsonb NOT NULL CHECK(jsonb_typeof(state_at_snapshot)='object'),
  PRIMARY KEY(owner_id,snapshot_id,ordinal), UNIQUE(owner_id,snapshot_id,session_id),
  FOREIGN KEY(owner_id,snapshot_id) REFERENCES genesis.sync_snapshots ON DELETE CASCADE
);
-- Snapshot state JSON is internal validated projection, not untrusted API body. Store individual REFINE immutable references before enabling that feature.
CREATE FUNCTION genesis.current_owner() RETURNS uuid LANGUAGE SQL STABLE AS $$SELECT nullif(current_setting('app.owner_id',true),'')::uuid$$;
REVOKE ALL ON FUNCTION genesis.current_owner() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.current_owner() TO genesis_app;
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['accounts','originals','search_projection','session_state','refine_revisions','session_links','operation_receipts','changes','purged_sessions','purged_operations','entitlements','sync_snapshots','sync_snapshot_items'] LOOP
    EXECUTE format('ALTER TABLE genesis.%I ENABLE ROW LEVEL SECURITY',t);
    EXECUTE format('ALTER TABLE genesis.%I FORCE ROW LEVEL SECURITY',t);
    EXECUTE format('CREATE POLICY owner_scope ON genesis.%I TO genesis_app USING (owner_id=genesis.current_owner()) WITH CHECK (owner_id=genesis.current_owner())',t);
  END LOOP;
END $$;
GRANT SELECT ON genesis.accounts,genesis.entitlements,genesis.purged_sessions,genesis.purged_operations TO genesis_app;
GRANT UPDATE(sync_seq) ON genesis.accounts TO genesis_app;
GRANT SELECT,INSERT ON genesis.originals,genesis.search_projection,genesis.session_state,genesis.refine_revisions,genesis.session_links,genesis.operation_receipts,genesis.changes,genesis.sync_snapshots,genesis.sync_snapshot_items TO genesis_app;
GRANT UPDATE(revision,trashed_at,title,tags,status,metadata_version,extensions) ON genesis.session_state TO genesis_app;
-- Auth role can perform narrow authentication on tokens/identities; no originals, state, changes or search access.
-- Role-level account lookup/creation and deletion coordination intentionally require separately reviewed procedures.
GRANT SELECT,INSERT,UPDATE(used_at) ON genesis.login_challenges TO genesis_auth;
GRANT SELECT ON genesis.identities TO genesis_auth;
GRANT SELECT,INSERT,UPDATE(last_seen_at,revoked_at) ON genesis.auth_sessions TO genesis_auth;
-- App credential cannot directly rewrite/delete originals/revisions/receipts, purge, alter entitlements or modify auth.
-- P0 service must check strict UTF-8 and Unicode code units and consistent projection before insert.
-- Real role integration tests, controlled purge/account-delete/snapshot cleanup, RLS policy for dedicated role(s),
-- complete Auth account creation and revocation transaction ordering, billing and LIVE migration are RELEASE GATES.
COMMIT;
