# BE-F01 — Typed changefeed and account-scoped cursor

**Base:** `250d14645b5ee1282450bb8dd4516566dda792ae` (BE-E02).
Exact BE-E02 CI run [52593242511](https://github.com/ambrecht/minimaltype-backend/actions/runs/52593242511) passed all three jobs.
Scope: authenticated delta only in the isolated private HTTP laboratory.
The public executable remains health-only; no migration, deployment, mail
provider, real account or private writing is involved.

## ADR: integrity-protected, stateless delta cursor

The contract already specifies an opaque, account- and epoch-scoped cursor.
The previous internal window had no wire cursor or typed event payload; E02
contract coverage deliberately rejected the unimplemented delta route. For
delta pagination we need no persistent per-cursor server state. A persistent
random cursor would require rows, expiry and cleanup for every emitted page.
Use an injected dedicated HMAC-SHA256 key (minimum 32 bytes). No new
dependency or table; the laboratory key is explicitly synthetic. The
canonical version-1 ASCII payload contains account UUID, epoch UUID,
position, optional frozen high-water and epoch-second expiry. Base64url
without padding is canonical; sign the exact payload with a domain-specific
prefix, verify the 32-byte MAC in constant time before decoding claims.
Unknown versions, wrong key, malformed, expired or out-of-range claims fail
with 410 `cursor_expired`. This is integrity protection, not encryption.
Treat tokens as opaque; no cursor contents or tokens should enter logs.

An active window's expiry and H are carried through every page, including its
last page, so replaying the same page with the same limit is deterministic.
A new window (no cursor, or a completed window cursor) freezes the current
committed account counter and receives a new 30-day server-clock deadline.
A new-window retry can observe later committed changes; reliable retries of
an already frozen window cannot. No privilege comes from a signed cursor.
Authentication (including fresh login), expected account, account state,
entitlement, epoch and sequence bounds are checked separately. No compaction
or epoch-changing product operations activated. Key replacement invalidates
old cursors; production key persistence, rotation and snapshot fallback
remain release gates. Keys must be generated from cryptographically secure
entropy in a later approved service provisioning step.

Primary sources actually consulted: [RFC 2104, §§2–3](https://www.rfc-editor.org/rfc/rfc2104)
for keyed message authentication and key selection; [PostgreSQL 17,
§13.3.2](https://www.postgresql.org/docs/17/explicit-locking.html#LOCKING-ROWS)
for shared row locks and writer exclusion. Implementation uses the existing
crypton/memory dependencies and existing transaction boundary.
The authorized JSON excerpts were also consulted: Bragilevsky, *Haskell in
Depth*, export pp. 399–400 (ordinary tagged alternatives; no GADT needed
here); Kleppmann, *Designing Data-Intensive Applications*, export pp. 245–246
and 345 (read skew and causal ordering motivate freezing a committed window);
Fontaine, *The Art of PostgreSQL*, export pp. 323 and 328 (visibility follows
commit and isolation must match the use case); Magda, *Just Use Postgres*,
export p. 360 (queue locking illustrates why skipping locked rows is
inappropriate for a gapless changefeed). The exact row-lock behavior above
was checked against the actual PostgreSQL 17 documentation. No book excerpts
are bundled into source or evidence.


## Implementation and safety

- Typed algebraic `ChangeEvent` with revision only where meaningful;
  archived is fixed revision 1. Stored-row decoder rejects contradictory
  kind/revision data; no new non-archive writer is enabled. Wire serialization
  is separate, emitting exact contract names, decimal strings, nullable
  revision identifier. Future feature writers must verify their semantics.
- `pullChangesPage`: authorize in owner transaction, load epoch and server
  clock under shared account lock, establish cursor window, load changes
  ordered by sequence with bounded limit, verify continuity, sign next
  position. No cursor returned if any storage/continuity validation fails.
  Same owner lock as existing committed sequence allocation; no cross-request
  open DB transaction. Very large sequence values remain signed
  int64 safe; JS receives decimal strings rather than numbers.
- Private GET `/api/v1/sync/pull` requires bearer and expected account.
  Default limit 100, explicit 1–500; duplicates, unknown parameters, empty
  cursor and noncanonical/out-of-range limits rejected; bounded raw query
  (8192 bytes), cursor 2048 characters, no request body. The E02 archive
  lane covers response allocation and transmission. Bounded delta responses
  contain references only, never manuscripts; original reads remain
  separate and independently authorized. All existing error/status rules
  retained. Contract audit resolves nested schema references only from
  repository files and checks query parameters on successful exchanges.
- CQ-013: isolated new `SyncSpec` Hspec module; existing test count and
  regression assertions preserved. CQ-015: current README/backlog updated.
  CQ-012 search worker remains independent; no speculative infrastructure.

## Verification

Native GHC 9.6.6 / PostgreSQL 17.12 synthetic cluster. Exact current candidate
tests: seeds 731711 and 148222; 51 Hspec examples and 400 generated property
cases each (including new HMAC roundtrip and actual parallel PostgreSQL
connections), original 9 migrations, 23-table backup/restore. Real HTTP:
seven archived originals, empty-start and split frozen window, later writes,
identical active-window retry, fresh grant same owner, full exact independent
original retrieval; foreign owner/credential mismatch, absent entitlement,
unknown/duplicate query parameters, tampered, expired, wrong-key (pure),
stale epoch, future/overflowing position, and missing stored sequence fail
closed. Deliberate synthetic corruption fixture only. OpenAPI-derived actual
checks for seven implemented operations and refusal of 18 planned operations,
including snapshot. Existing E02 reliability, identity, archive and recovery
tests unchanged. Strict GHC warnings, Ormolu, nine schema tests and negative
identity construction probes retained. CI target 9.10.3 and TypeScript
adapter jobs are separate verification gates, not inferred from native tests.

## Remaining work

BE-F02: bounded materialized snapshots with immutable originals, frozen
lifecycle and metadata, expiry and verified completion. No active retention,
compaction or purge until recovery proves full archive integrity. BE-F03:
real frontend outbox, atomic IndexedDB apply/cursor, user account transitions
and offline recovery; no WRITE dependency. CQ-012 and remaining CQ-013
test groups are open. Actual BFF, deployment, operational security, production
key handling, account data migration and public release remain unapproved.

## Quality Guide acceptance (§18)

- [x] Actual base, affected code, contract and tests inspected.
- [x] Concrete reason, bounded scope; readable names, types and flow.
- [x] No speculative abstraction; domain, SQL, DTO and HTTP boundaries.
- [x] Original integrity, account isolation and local WRITE unchanged.
- [x] Expected errors/effects explicit; wire contract and migrations unchanged.
- [x] Native build, format/warnings, property, PostgreSQL, actual HTTP,
  contract, security and restore evidence executed and documented.
- [x] Limitations and backlog recorded; no unapproved production changes.
- [ ] Exact target CI on the reviewable commit (mandatory before closure).
