-- Private-test confirmed publication records only. No public visibility,
-- reader, SSE, archive reference or automated retention/deletion.
BEGIN;
CREATE TABLE genesis.prod_live_broadcasts (
 owner_id uuid NOT NULL REFERENCES genesis.accounts(owner_id) ON DELETE CASCADE,
 broadcast_id uuid NOT NULL,
 created_at timestamptz NOT NULL CHECK(isfinite(created_at)),
 expires_at timestamptz NOT NULL CHECK(isfinite(expires_at) AND expires_at>created_at AND expires_at<=created_at+interval '15 minutes'),
 stopped_at timestamptz CHECK(stopped_at IS NULL OR (isfinite(stopped_at) AND stopped_at>=created_at)),
 last_sequence integer NOT NULL DEFAULT 0 CHECK(last_sequence BETWEEN 0 AND 1000),
 total_bytes integer NOT NULL DEFAULT 0 CHECK(total_bytes BETWEEN 0 AND 2097152),
 PRIMARY KEY(owner_id,broadcast_id)
);
CREATE UNIQUE INDEX prod_live_one_active_owner ON genesis.prod_live_broadcasts(owner_id) WHERE stopped_at IS NULL;
CREATE TABLE genesis.prod_live_segments (
 owner_id uuid NOT NULL,
 broadcast_id uuid NOT NULL,
 event_id uuid NOT NULL,
 sequence integer NOT NULL CHECK(sequence BETWEEN 1 AND 1000),
 segment_utf8 bytea NOT NULL CHECK(octet_length(segment_utf8) BETWEEN 1 AND 20000),
 segment_sha256 bytea GENERATED ALWAYS AS (sha256(segment_utf8)) STORED,
 created_at timestamptz NOT NULL CHECK(isfinite(created_at)),
 PRIMARY KEY(owner_id,broadcast_id,event_id),
 UNIQUE(owner_id,broadcast_id,sequence),
 FOREIGN KEY(owner_id,broadcast_id) REFERENCES genesis.prod_live_broadcasts(owner_id,broadcast_id) ON DELETE CASCADE
);
CREATE TABLE genesis.prod_live_receipts (
 owner_id uuid NOT NULL,
 operation_id uuid NOT NULL,
 broadcast_id uuid NOT NULL,
 event_id uuid,
 kind text NOT NULL CHECK(kind IN ('start','append','stop')),
 request_sha256 bytea NOT NULL CHECK(octet_length(request_sha256)=32),
 sequence integer NOT NULL CHECK(sequence BETWEEN 0 AND 1000),
 state text NOT NULL CHECK(state IN ('active','ended')),
 segment_sha256 bytea CHECK(segment_sha256 IS NULL OR octet_length(segment_sha256)=32),
 committed_at timestamptz NOT NULL CHECK(isfinite(committed_at)),
 PRIMARY KEY(owner_id,operation_id),
 CHECK((kind='append')=(event_id IS NOT NULL)),
 CHECK((kind='append')=(segment_sha256 IS NOT NULL)),
 CHECK((kind='stop')=(state='ended')),
 CHECK(kind<>'start' OR sequence=0),
 CHECK(kind<>'append' OR sequence>0),
 FOREIGN KEY(owner_id,broadcast_id) REFERENCES genesis.prod_live_broadcasts(owner_id,broadcast_id) ON DELETE CASCADE,
 FOREIGN KEY(owner_id,broadcast_id,event_id) REFERENCES genesis.prod_live_segments(owner_id,broadcast_id,event_id) ON DELETE CASCADE
);
-- Existing exact production-context group only; ordinary/Alpha app
-- membership alone has no authority over publication records.
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['prod_live_broadcasts','prod_live_segments','prod_live_receipts'] LOOP
   EXECUTE format('ALTER TABLE genesis.%I ENABLE ROW LEVEL SECURITY',t);
   EXECUTE format('ALTER TABLE genesis.%I FORCE ROW LEVEL SECURITY',t);
   EXECUTE format('CREATE POLICY prod_live_owner ON genesis.%I TO genesis_prod_context_api USING(owner_id=genesis.current_owner()) WITH CHECK(owner_id=genesis.current_owner())',t);
   EXECUTE format('REVOKE ALL ON genesis.%I FROM PUBLIC',t);
 END LOOP;
END $$;
GRANT SELECT,INSERT ON genesis.prod_live_broadcasts,genesis.prod_live_segments,genesis.prod_live_receipts TO genesis_prod_context_api;
GRANT UPDATE(stopped_at,last_sequence,total_bytes) ON genesis.prod_live_broadcasts TO genesis_prod_context_api;
COMMIT;
