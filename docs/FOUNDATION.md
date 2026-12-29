# Initial foundation verification — historical baseline, 29 December 2026

> Historical initial 18-test development baseline, not the current project status.
> For current verified identity and restore evidence see [BE-D01](QUALITY_CYCLE_BE-D01.md)
> and [BE-D02](QUALITY_CYCLE_BE-D02.md).

This experimental foundation contains an isolated Haskell domain, strict archive JSON parser, PostgreSQL archive/receipt service and internal contiguous pull-window service. The Servant executable exposes **only** `/api/health`, bound to loopback. No private HTTP route is wired: the actual identity verifier, revocation-in-transaction check, opaque cursor/epoch implementation, full snapshot and cloud adapter persistence are separate release gates. Do not deploy this executable as a product or attach it to a real account/database.

## Executed on a disposable Linux x86_64 Debian 13 lab

Official signed Debian snapshot 2026-12-21, 158 binary package checksums recorded. Extracted without sudo into `/tmp`; pinned native GHC 9.6.6, Aeson 2.1.2.1, Servant-server 0.20.2, Warp 3.3.31, postgresql-simple 0.7.0.0, crypton 0.34, PostgreSQL 17.12. This is a tested native baseline, **not** a compiled GHC 9.10.3/Stack LTS 24.71 target. Dependencies and parser behavior must be revalidated for that target.

- `scripts/provision-lab.sh`: official APT lists pinned, cached checksum replay/extraction and package DB relocation verified; clean downloads independently performed using the same snapshot. No system installation.
- `scripts/run-native-lab.sh`: 18 Hspec examples passed, real disposable PostgreSQL migration, real restricted `mt_app` role and owner scope, two synthetic accounts, exact shared UTF-8 bytes incl NUL/CRLF/decomposed/Persian/emoji/whitespace, canonical request SHA golden fixture, exact shared frontend receipt fixture, invalid Unicode, escaped duplicate keys, unknown owner, size limits, search projection/hash verified independently, foreign read denied, account mismatch, same-UUID across owners, same text/different IDs, operation conflict, app UPDATE denied, transaction-local context reset, purged op/session rejection, injected receipt failure rollback and no sequence gap, 100 duplicate requests through 10 concurrent connections stored once, 100 independent IDs with identical text all stored, frozen high-water drain held while a later commit appended. Repeated run passed 18/18. Actual local Servant GET health response parsed and checked.
- `python3 contracts/contract-tests/test_schemas.py`: 9 passed. The previously reviewed isolated frontend probe passed separately on the actual frontend; not re-run as part of this backend lab. No browser-to-cloud test or deployed application claimed.

## Remaining gates

Implement real Identity module with verified opaque token, revocation, per-account transaction context checks, no fallback; ensure role separation and expiry races. Keep cloud data requests disabled until this is proven. Implement exact HTTP response errors/auth checks, separate BFF, full immutable GET DTO, cryptographically protected owner/epoch cursors and durable snapshots. Integration tests for real API including response loss/timeout/cursor expiry and IndexedDB outbox are still needed. No production data migration or commercial accounts. Rigorous JSON parser dependency checking on selected Stack target. App-role search projection and declared UTF16 count correctly derived in tested Haskell service; DB byte bound/hash integrity alone does not enforce projection derivation against a compromised runtime. Purge/compaction maintenance roles not yet implemented; no automatic deletion. Existing data remains untouched. Read/export after subscription grace must be a dedicated contract, not blanket upload entitlement.
