# BE-F03 — Browser Cloud integration preparation

**Base:** `73907dce292e4d09b627847d5bf9208135e34dee` (BE-F02).
Exact BE-F02 [CI run 52597925208](https://github.com/ambrecht/minimaltype-backend/actions/runs/52597925208) passed all three jobs.
Scope: contract adapter and isolated IndexedDB/HTTP integration laboratory.
No actual product BFF, deployed frontend, real account, manuscript, cloud
service or production migration. Follow-up priority: MVP-0 usable prototype.

## Reproduced defects

The existing TS adapter accepted zero lifecycle/resource revisions, archived
events with revision other than 1, missing REFINE revision ID and revision
IDs on non-REFINE events. Added concrete negative cases to the existing
branch tests, reproduced two failing test groups (missing expected rejection).
The producer's typed BE-F01 model now has a matching discriminated TS
reader. Future additive properties explicitly do not acquire persistence
semantics. Cloud resource validation checks actual UTF-8 digest, canonical
UUID/time, positive revision, metadata and owner; archive ACK retains the
existing stricter match to the pending original and disallows trashed ACKs.
Snapshot reader independently verifies each original, stable owner/epoch/ID/H,
strict ordering, page bounds and exclusive nextPage/resumeCursor.

## ADR: independent durable Cloud store

Actual local WRITE archive remains the source of truth. This probe uses only
a database whose name begins `minimaltype-cloud-lab-`; it cannot open
minimalType's existing archive DB. Code is split into database/account
boundary, outbox, sync state and pure receipt/snapshot/delta validation.
No new runtime dependency. Caller explicitly selects an already-verified
account; the local random generation is a compare-and-swap race guard,
never authentication authority. Logout changes it, never deletes local
originals, pending requests or mappings. No access token is stored in IDB.

- Atomic unique local/remote mapping and stable operation in an outbox,
  after independent finalized local storage. Identical retries safe; changed
  payload/identity rejected. A valid POST receipt *and* independent GET
  verify before marking the durable entry synced; no network or cryptography
  inside the write transaction. Synced rows retained in the lab for audit;
  bounded acknowledgement retention and portable identity migration before
  product integration.
- Snapshot pages verify before opening a short transaction. Stage new
  generation without exposing a partial archive or interrupting existing
  view; commit page records and next position together. Final transaction
  flips active generation and cursor atomically. Abandonment retires only
  staging. Explicit bounded 100-key cleanup touches managed cloud caches
  only; outbox, mapping and the independent archive cannot be removed.
  At most active, staging or retired generation; new staging waits for
  retired cleanup. No silent replacement of independent local data.
- Archive-only delta fetches and verifies each referenced original then
  atomically commits records plus cursor with account and old-cursor CAS.
  Unknown or not-yet-active event operations reject without advancement.
  Maximum 16 changes/24 MiB decoded text per client delta request; retry a
  larger response with a smaller limit and identical prior cursor.
  Snapshot reader max 100/16 MiB decoded text. Managed-cloud and outbox
  cursor reads cap results at 100 and conservative 16 MiB; continuation
  uses the last visible UUID, not numeric remote IDs. No unbounded bulk
  original load. Network transport needs its own pre-JSON byte limits in
  the actual BFF; these functions do not pretend to be that BFF.
- Transactions request strict durability and await completion rather than
  individual request success. A strict durability hint is not protection
  against browser clearing, storage eviction or device loss. Actual rollback
  and browser-process restart are tested.

Consulted [IndexedDB 3.0 specification](https://www.w3.org/TR/IndexedDB-3/)
for transaction lifecycle, atomic writes/rollback and durability hint.
Kleppmann, *Designing Data-Intensive Applications*, supplied JSON export
p.456 for snapshot offset; pp.245–246 for consistent state. No book text
shipped.

## Verification

- Node 24.24.0, TypeScript 5.9.3, Prettier 3.6.2: 16 contract-boundary
  tests; existing archive/delta checks and three new snapshot cases.
- Actual persistent-browser contexts in Chromium 143.0.7499.0 and WebKit
  26.0 (Playwright 1.57.0). Both: full browser-process restart with pending
  outbox/staging; wrong receipt/original, identity collision, duplicate
  operation, actual IDB constraint abort after a prior successful request,
  actual delta rollback after partial put, account switch during pending
  fetch; exact Unicode/NUL/CRLF, final activation, bounded page read and
  managed cache cleanup, separate local original survives; offline queue.
- Optional browser integration from the isolated native Haskell/PostgreSQL
  harness: both browsers request actual account, archive real synthetic
  original, exact idempotent POST replay, independent GET, actual snapshot,
  actual delta and second fresh IDB device; separate local original first.
  Test-only same-origin loopback bridge holds a synthetic bearer in a
  mode-0600 temporary file outside browser/source, no token in IDB.
  This is **not** real BFF authentication, CSRF/session lifecycle or actual
  product UI. All endpoint regression checks, 52 Hspec/400 properties,
  ten migrations, 23-table backup/restore remain.
- Reproduced and verified actual frontend validator compatibility at
  `ambrecht/minimalType` authorized `genesis/monochrome-instrument`
  HEAD `874ea898eb904389b8afbc625ac10a7c7c70eee0`. Downloaded 42 exact
  source dependency files with all Git blob hashes matching; actual
  `run-frontend-probe.sh` used installed matching Zod 3.25.67, real
  `assertSavedSessionResponse`, archive DTO normalization and REFINE
  numeric local ID, exact text. This is a targeted source compatibility
  probe, not full frontend build or an integrated feature.
- Reproduction in repo (separate source-only lab):
  `npm ci --ignore-scripts --no-audit --no-fund`, `npm run format:check`,
  `npm run typecheck`, `npm test` from contracts/adapter. Emit browser JS
  using `node_modules/.bin/tsc -p tsconfig.json --noEmit false
  --rewriteRelativeImportExtensions true --outDir /tmp/mt-f03-adapter-js`.
  Use existing pinned Playwright 1.57.0 module, compiled directory,
  Chromium executable and WebKit browser install via environment as in
  idb-browser.mjs; set `MT_F03_BROWSER_E2E=1` for native lab script to
  execute the actual backend/browser vertical slice. No new dependency
  added solely to run two local installed browsers.
  Target CI currently runs pure adapter and native backend without the
  optional browsers; it does not imply browser proof.

## Concrete handoff to MVP-0 actual product

Frontend exact source audit: `features/preview/session-finalization.ts`
verifies an independently persisted local archive receipt before retiring
the local pending original. `features/preview/archive-store.ts` stores
`LabState` via atomic idb-keyval update. `preview-api.ts` local POST
assigns numeric ID plus archive operation ID. `lib/isolated-preview.ts`
blocks remote service in the local instrument. Preserve those boundaries.
Current `LabState` lacks durable archive lineage UUID; portable backup v1
remaps IDs and its session schema omits archive operation identity. Actual
cloud enrollment and portable restore therefore need an explicit
lineage/global-identity policy before automatic historic upload. Do not
derive global UUID from a mutable number or text hash; duplicate texts are
distinct writing acts. MVP-0 can enroll new local sessions only after
explicit Cloud activation, no historical upload; keep old portable v1
receipts unchanged and stage a versioned identity extension separately.

Next: MVP-001 isolated persistent test instance of existing Haskell modules;
MVP-002 local secure BFF and voluntary login; MVP-003 actual local
archive hook after durable receipt, recovery scan/idempotent outbox; MVP-004
minimal Cloud panel outside WRITE; MVP-005 offline/retry/account-switch
tests; MVP-006 startable separate product with instructions. Existing
snapshot/delta remain tested but automatic multi-device UI is deferred.
Backend/real frontend identity integration, secure real BFF, host-specific
cookie lifecycle, production key handling, actual device acceptance and any
external deployment all remain gates. No production modification.

## Quality Guide acceptance (§18)

- [x] Actual base, affected contracts and actual frontend shape inspected.
- [x] Concrete defects reproduced and fixed; readable named validation and
  transaction boundaries, controlled effects; no new runtime dependency.
- [x] Byte-exact originals, account isolation, local archive/WRITE independence.
- [x] Actual Node/TypeScript, PostgreSQL, HTTP and two-browser tests,
  real transaction failures and independent frontend validators.
- [x] API and migration semantics unchanged; known risks and open gates explicit.
- [x] Source diff remains isolated from real user data and production.
- [ ] Exact target CI on the reviewable commit.
