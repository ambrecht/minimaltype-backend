-- Original archive sequence is permanent identity metadata, independent of
-- later changefeed retention. This does not enable compaction.
BEGIN;
ALTER TABLE genesis.originals ADD COLUMN archive_seq bigint;
UPDATE genesis.originals o SET archive_seq=c.seq FROM genesis.changes c
 WHERE c.owner_id=o.owner_id AND c.session_id=o.session_id AND c.kind='archived';
-- Fail migration if historical source is incomplete/ambiguous; never infer.
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM genesis.originals WHERE archive_seq IS NULL) OR EXISTS(SELECT 1 FROM genesis.changes WHERE kind='archived' GROUP BY owner_id,session_id HAVING count(*)<>1) THEN
  RAISE EXCEPTION 'missing or ambiguous archive reference'; END IF;
END $$;
ALTER TABLE genesis.originals ALTER COLUMN archive_seq SET NOT NULL;
ALTER TABLE genesis.originals ADD CONSTRAINT archive_seq_positive CHECK(archive_seq>0), ADD CONSTRAINT archive_seq_owner_unique UNIQUE(owner_id,archive_seq);
COMMIT;
