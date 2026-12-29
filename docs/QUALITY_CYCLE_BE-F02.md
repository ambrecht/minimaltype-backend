# BE-F02 — Bounded snapshot recovery

**Base:** `ce4fc14b8479c6b7b136e1ae0c4dff8506081ae7`, BE-F01 typed delta.
Exact BE-F01 [CI run 52595394638](https://github.com/ambrecht/minimaltype-backend/actions/runs/52595394638) passed all three jobs.
Only the isolated loopback HTTP laboratory and disposable PostgreSQL are
changed. The ordinary executable remains health-only; no production account,
private text, external provider, frontend deployment, compaction or purge.

## ADR: immutable manifest rather than a long-lived transaction

The approved recovery contract already includes a paged snapshot, exact
session objects and a final resume cursor. BE-F01 tested this route as
unimplemented. A transaction held open across network requests would pin
database resources and couple recovery to a particular process. Re-reading
live data each time would mix lifecycle state and later writes; materializing
another copy of all manuscript bytes would be unnecessary storage.

Create a bounded manifest in the existing snapshot tables, under the same
verified account's exclusive lock as archive commits. It contains stable
session IDs ordered by UUID, contiguous ordinals, frozen lifecycle and
metadata, and the original's SHA-256 reference. Original bytes remain in
their existing immutable resource. Keep an explicit manifest count and
frozen epoch/high-water. Use a short (one hour) fixed deadline; on a repeat
start for the same valid epoch/high-water reuse its immutable manifest.
Later requests open independent shared-owner transactions. Snapshot
construction never reserves a long transaction across HTTP request boundaries.

An independent signed continuation purpose (`s1`) binds account, epoch,
snapshot ID, next ordinal and expiry. It cannot be used as a delta token;
no token grants any access by itself. Each page requires active identity,
expected owner, current epoch and cloud sync entitlement. Validate against
the stored manifest and server clock. Unknown, tampered, expired or
wrong-account/epoch tokens produce 410; missing, corrupted or purged data
produces a sanitized retryable 503, not a fictional empty page. No page
advances past an unread or damaged record. The final page verifies manifest
count and ordinal bounds before emitting a delta cursor at the frozen H.
The client must still independently verify and atomically stage every
original before adopting that cursor; this is BE-F03, not server-side proof
of a client's durable recovery.

Literature from the supplied authorized JSON editions: Kleppmann,
*Designing Data-Intensive Applications*, export p.456 (initial snapshot
must correspond to a known change-log position), pp.245–246 (read skew)
and p.464 (retention versus immutability). Fontaine, *The Art of PostgreSQL*,
export p.328 (isolation and consistent backups). Also checked actual
[PostgreSQL 17 CREATE POLICY](https://www.postgresql.org/docs/17/sql-createpolicy.html)
for restrictive DELETE policies and
[JSON functions](https://www.postgresql.org/docs/17/functions-json.html)
for explicit frozen record projection. No source book text shipped.

## Concrete limits and operation

- Maximum 50,000 entries and conservative 64 MiB projected manifest metadata
  budget per snapshot. Preflight bounded to 50,001 candidates, checks valid
  metadata and missing state before creating rows; over-limit returns the
  contract's 413 `text_too_large` (no partial/truncated archive). This is
  a deliberately limited lab scope, not measured production capacity.
- At most four unexpired manifests per account; if all are occupied and
  none can be reused, 503. On initial requests, prune at most one expired
  own manifest and its dependent items under the owner lock. No background
  worker. Accounts that never return can retain expired manifest rows;
  fleet-wide bounded maintenance and capacity policy are separate gates.
- Maximum 100 sessions / 16 MiB encoded response. Read and verify one
  full session at a time; measure its actual JSON byte length and keep
  8 KiB for envelope/separators. If the next complete record would exceed
  the budget, stop before it; a legal max-size original fits. A single
  E02 archive lane covers allocation and response transmission. One extra
  candidate may briefly be allocated during size calculation; no unlimited
  bulk originals query or collection. Snapshot preflight and first page
  are one bounded transaction; large accounts may need retry if the lab's
  existing lock/statement limits are reached. No performance SLA claimed.
- Frozen state projection checks exact v1 key set and JSON primitive types,
  including string tags, before shared persistence decoder checks canonical
  metadata, UTF-8 bytes, code units, original digest and timestamps. No
  duplicate original validation implementation.
- Private GET `/api/v1/sync/snapshot`; only optional single page token.
  `SnapshotContinuation` makes nextPage and resumeCursor mutually exclusive.
  Existing OpenAPI schemas unchanged; contract audit now checks all eight
  implemented routes, 17 deferred routes refused.

## Migration and rollback

Migration 010 adds bounded nullable `item_count` and an expiry index. Legacy
experimental manifests are preserved, not reinterpreted as valid new
snapshots. Adds only DELETE on transient snapshot parents with an additional
restrictive expiry-only policy; original, change, receipt and direct item
delete privileges remain denied. Cascading cleanup deletes only dependent
snapshot items. No live text is removed. Existing nine migrations unchanged;
canonical manifest verified. Synthetic nonempty upgrade verifies retained
legacy row, item and byte-exact original. Revert service code to BE-F01 if
needed; additive database columns and expired-manifest restricted policy
need not be dropped. No production rollback required because migration
is laboratory-only. Any later purge must invalidate affected manifests and
advance epoch before activation.

## Verification and limitations

Native GHC 9.6.6 / PostgreSQL 17.12. Seeds 731711 and 148222; 52 Hspec
examples / 400 generated property cases, strict warnings and negative
authentication probes, Ormolu, nine schema tests, all ten migrations and
23-table fresh-cluster archive/identity/**nonempty snapshot** restore.
Real HTTP snapshot test: 104 original sessions, two with 1.5M NUL code units;
100-record page cap and byte cap split large records, every UTF-8 byte and
digest checked, initial/repeated pages, mutable metadata deliberately
changed in synthetic DB fixture after manifest creation, later real
archive, separate newly started backend process with independent DB
connections and same configured laboratory key, interrupted response and
retry, stable final resume and delta returning only the later archive.
Actual missing item, changed original bytes, invalid frozen tag type,
wrong digest and purged marker fail closed; foreign account, cross-purpose,
tampered, stale-epoch/expired token rejected. Expired cleanup preserves
all 105 originals. Count and conservative metadata-budget tests reject
oversize synthetic archive without partial snapshot. RLS role test denies
active/foreign deletion and preserves original/change permissions.
E02 reliability, identity, archive and F01 delta regressions retained.
The first exploratory run had an editing-during-shell-execution error after
the successful HTTP suite; only subsequent uninterrupted runs count as
acceptance. Target CI and TypeScript adapter jobs must be verified on the
exact published commit; not inferred from native execution.

No real frontend IDB integration, genuine production BFF, full service
restart during an active production workload, REFINE references, permanent
delete or compaction claimed. The fresh process specifically proves no
in-memory continuation dependence. Metadata mutation test is a synthetic
fixture, not an enabled metadata API. Further work: F03 durable outbox and
snapshot staging/merge, account transition, atomic cursor application; CQ-012
search supervision and CQ-013 remaining test groups. Production unchanged.

## Quality Guide acceptance (§18)

- [x] Actual base, affected contract, module boundaries and tests reviewed.
- [x] Concrete bounded snapshot responsibility, typed continuation, no speculative framework.
- [x] Shared validation and explicit error/effect/transaction semantics.
- [x] Original integrity, owner isolation, local WRITE and old APIs preserved.
- [x] Additive migration and actual PostgreSQL role/upgrade/recovery tests.
- [x] Native format/warnings, unit/property, security, HTTP and regression evidence.
- [x] Limitations, rollback, backlog, diff and source-only delivery recorded.
- [ ] Exact target CI on the reviewable commit (mandatory before closure).
