-- Additive, review-only migration: original/receipt/change atomic, search separately recoverable.
BEGIN;
DROP INDEX genesis.search_projection_idx;
CREATE TABLE genesis.search_jobs (
  owner_id uuid NOT NULL, session_id uuid NOT NULL,
  state text NOT NULL DEFAULT 'pending' CHECK(state IN ('pending','indexed','failed')),
  attempts integer NOT NULL DEFAULT 0 CHECK(attempts BETWEEN 0 AND 5),
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  last_error text CHECK(last_error IS NULL OR last_error IN ('projection_failed','invalid_original')),
  PRIMARY KEY(owner_id,session_id),
  FOREIGN KEY(owner_id,session_id) REFERENCES genesis.originals ON DELETE CASCADE
);
CREATE INDEX search_job_pending_idx ON genesis.search_jobs(owner_id,next_attempt_at,session_id) WHERE state='pending';
CREATE TABLE genesis.search_chunks (
  owner_id uuid NOT NULL, session_id uuid NOT NULL, chunk_no integer NOT NULL CHECK(chunk_no>=0),
  text_for_search text NOT NULL CHECK(octet_length(text_for_search)<=16384),
  PRIMARY KEY(owner_id,session_id,chunk_no),
  FOREIGN KEY(owner_id,session_id) REFERENCES genesis.originals ON DELETE CASCADE
);
CREATE INDEX search_chunks_idx ON genesis.search_chunks USING gin(to_tsvector('simple'::regconfig,text_for_search));
-- Previous committed originals are queued; no original is rewritten.
INSERT INTO genesis.search_jobs(owner_id,session_id) SELECT owner_id,session_id FROM genesis.originals;
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['search_jobs','search_chunks'] LOOP
    EXECUTE format('ALTER TABLE genesis.%I ENABLE ROW LEVEL SECURITY',t);
    EXECUTE format('ALTER TABLE genesis.%I FORCE ROW LEVEL SECURITY',t);
    EXECUTE format('CREATE POLICY owner_scope ON genesis.%I TO genesis_app USING (owner_id=genesis.current_owner()) WITH CHECK (owner_id=genesis.current_owner())',t);
  END LOOP;
END $$;
GRANT SELECT,INSERT ON genesis.search_jobs,genesis.search_chunks TO genesis_app;
GRANT UPDATE(state,attempts,next_attempt_at,last_error) ON genesis.search_jobs TO genesis_app;
COMMIT;
