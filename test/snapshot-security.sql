-- Disposable fixture only: demonstrate least privilege for temporary manifests.
BEGIN;
INSERT INTO genesis.sync_snapshots(owner_id,snapshot_id,epoch,high_water,expires_at,item_count)
SELECT owner_id, '00000000-0000-4000-8000-000000000101', sync_epoch, sync_seq,
       clock_timestamp()+interval '1 hour',0
FROM genesis.accounts WHERE owner_id='fba009a3-bdc3-4675-8217-61c259bca6ee';
INSERT INTO genesis.sync_snapshots(owner_id,snapshot_id,epoch,high_water,expires_at,item_count)
SELECT owner_id, '00000000-0000-4000-8000-000000000102', sync_epoch, sync_seq,
       clock_timestamp()-interval '1 hour',0
FROM genesis.accounts WHERE owner_id IN ('fba009a3-bdc3-4675-8217-61c259bca6ee','fba009a3-bdc3-4675-8217-61c259bca6ef');

SET LOCAL ROLE mt_app;
SELECT set_config('app.owner_id','fba009a3-bdc3-4675-8217-61c259bca6ee',true);
DO $$
DECLARE removed bigint;
BEGIN
    DELETE FROM genesis.sync_snapshots WHERE snapshot_id='00000000-0000-4000-8000-000000000101';
    GET DIAGNOSTICS removed = ROW_COUNT;
    IF removed <> 0 THEN RAISE EXCEPTION 'runtime deleted active manifest'; END IF;

    DELETE FROM genesis.sync_snapshots WHERE snapshot_id='00000000-0000-4000-8000-000000000102';
    GET DIAGNOSTICS removed = ROW_COUNT;
    IF removed <> 1 THEN RAISE EXCEPTION 'runtime deletion not bounded to own expired manifest'; END IF;

    IF has_table_privilege('mt_app','genesis.originals','DELETE')
       OR has_table_privilege('mt_app','genesis.changes','DELETE')
       OR has_table_privilege('mt_auth','genesis.sync_snapshot_items','SELECT')
       OR has_table_privilege('mt_app','genesis.sync_snapshot_items','DELETE') THEN
        RAISE EXCEPTION 'snapshot cleanup expanded private resource privileges';
    END IF;
END $$;
RESET ROLE;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM genesis.sync_snapshots
        WHERE owner_id='fba009a3-bdc3-4675-8217-61c259bca6ef'
          AND snapshot_id='00000000-0000-4000-8000-000000000102') THEN
        RAISE EXCEPTION 'foreign expired manifest removed';
    END IF;
END $$;
ROLLBACK;
\echo PASS snapshot role cleanup restricted to own expired manifests, no original or change deletion
