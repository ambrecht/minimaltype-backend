# Migration principle

New schema and isolated synthetic database first. Inventory legacy schema and verified ownership only with explicit permission. Rehearse restore on test data. Stable import ledger maps legacy numeric IDs to UUIDs, quarantine unknown owners, retain exact stored original text and verify independent counts/hashes/relationships. Never infer ownership or deduplicate by matching text. One authoritative write path at cutover. Rollback after new writes requires tested replay of those writes. Public code is not approval for production data import or deployment.
