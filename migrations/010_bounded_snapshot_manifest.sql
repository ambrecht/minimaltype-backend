BEGIN;

-- Legacy experimental rows are retained; NULL identifies a manifest never
-- verified by the bounded recovery implementation. New manifests set a count.
ALTER TABLE genesis.sync_snapshots
    ADD COLUMN item_count bigint
    CHECK (item_count BETWEEN 0 AND 50000);

CREATE INDEX snapshot_expiry_idx
    ON genesis.sync_snapshots(owner_id, expires_at);

-- Only snapshot manifests, never original text or change/receipt history.
-- Existing FORCE RLS limits deletion to the transaction's verified owner.
-- The service deletes only bounded expired manifests under the owner lock.
GRANT DELETE ON genesis.sync_snapshots TO genesis_app;
CREATE POLICY expired_snapshot_only ON genesis.sync_snapshots
    AS RESTRICTIVE FOR DELETE TO genesis_app
    USING (expires_at <= clock_timestamp());

COMMIT;
