# BE-E01 — Secure private HTTP archive vertical slice

**Base:** `6ea33ffe8309212773eb004c83a2acfd1027f149` (BE-D03-T01).
Exact T01 [CI 52585127746](https://github.com/ambrecht/minimaltype-backend/actions/runs/52585127746) passed all three jobs with 45 Hspec/300 properties, deadline and delivery-budget checks and 23-table recovery. The founder's 19:17 engineering directive prioritizes a verified full
login → account → archive → independent read → logout workflow.
This is isolated development only; no real user, mail delivery, public route,
production deployment or production database.

**Exact target verification:** [CI 52587405497](https://github.com/ambrecht/minimaltype-backend/actions/runs/52587405497) passed all three jobs for 5dcfe99f4b6a734c65533d7fa4b1aa85de933717; actual GHC9.10.3, 45 Hspec/300 properties, full HTTP suite and 23-table recovery.

## Actual implementation

The existing private identity WAI application is now composed with the
authenticated account and archive transport behind a Servant versioned
`"api" :> "v1" :> Raw` mount. Raw is deliberate: enforce strict body and
allocation limits before JSON decoding, without duplicating domain rules.
The normal executable stays health-only; only the separate synthetic
HTTP test binary constructs the private API.

- GET `/api/v1/account`: real verified account, current typed entitlements
  and effective `sessionExpiresAt`, consistent with the fixed P0 token deadline.
  No implicit paid entitlement when an account is created.
- POST `/api/v1/sessions`: authenticate on the dedicated identity connection,
  release it, require one canonical `X-Expected-Account` and
  `Idempotency-Key`, bound and strictly decode the body, invoke existing
  atomic archive operation; new 201 or replay 200 with the approved receipt.
- GET `/api/v1/sessions/{sessionId}`: verified account/expected-account
  binding, canonical UUID, complete session resource including original
  exact UTF-8 bytes, independently checked SHA-256 and UTF-16 length, start/
  completion/archive timestamps, lifecycle revision, trash status and
  validated metadata. Own purged 410, foreign/unknown 404; no entitlement
  needed to read the retained owned original.

Migration 009 adds the narrow authenticated-session detail function owned
by the existing non-login token checker, returns only verified account and
effective expiry. Previous scalar authentication function delegates to the
same check. No credential rows modified; nonempty upgrade preserves an
active grant and rejects previously expired legacy credentials. Application
role cannot execute token lookup or inspect authentication tables; runtime
auth role cannot read manuscripts. No change to any wire schemas or
OpenAPI contract.

The already verified account capability now has the effective session
deadline, not a caller-supplied timestamp. Entitlement lookup remains in
the entitlement policy. Original read uses a distinct structured persistence
row, a typed domain read model (including validated metadata/status) and
the explicit versioned JSON serializer. Unknown metadata schema version,
oversize metadata or inconsistent bytes/digest/revision are storage failures,
not silently truncated or invented values. Original/state lookup uses an
owner-scoped join under the shared account lock.

A single concrete `withAuthorizedAccount` transaction entrypoint now
coordinates expected-account check, transaction, local owner context,
account lock, token revalidation, entitlement, then callback on the supplied
transaction connection. The previously separate low-level owner and
authorization helpers are no longer exported. Writing, read, sync and
search call the same entrypoint; no new monad/repository framework.
Existing owner lock ordering, atomic commit/receipt, projection separation
and revocation behavior remain unchanged.

## Resource and transport boundary

Shared explicit private transport guards, typed sanitized failures,
no-store/no CORS. Separate identity and archive-role connection slots; a busy
slot refuses immediately (503), no waiter queue. Archive slot spans body
admission and transaction so two large bodies cannot accumulate concurrently
in this lab; credential and expected-account checks happen before the large
read. 13 MiB archive wire cap (existing strict decoder), 4 KiB identity
wire cap, both actual chunks and declared lengths; 4-second elapsed body
deadline, reject and close on too-large, timed-out or rejected uploads.
Actual abort releases slot, and logout can race while an archive body is read
because initial identity slot is already free. The writing transaction must
recheck the token after account lock. No claim of production load capacity,
HTTP proxy/request-smuggling protection, TLS, per-IP admission or
whole-server connection/time limits.

## Executed HTTP acceptance

Real loopback HTTP through the Haskell Servant/WAI server and actual
PostgreSQL. Python acceptance is organized into identity/security and archive
scenarios with shared concrete HTTP/schema/lab helpers. Synthetic GET/HEAD
scanner bridge remains a test surrogate (no real browser BFF).

| Case | Actual result |
| --- | --- |
| Identity issuance, GET/HEAD, one-use POST, expiry, logout | Existing real suite passes; simultaneous HTTP redemption grants once, other denied/busy. |
| Login-CSRF/account switch | Direct browser headers denied; test bridge rejects cross-origin and extra login with existing cookie. |
| Account | JSON schema validated account+exact issued deadline; no default entitlement, explicit synthetic entitlement reflected. |
| Forbidden expected account, unauthenticated, malformed/duplicate JSON | 403/401/400, no archive effect. |
| Archive and independent GET | Actual 201 receipt, exact text including decomposed/CRLF/Persian/emoji/NUL, validated full original JSON and SHA-256. |
| Replay/conflict/foreign/purged | 200 exact stable receipt, changed payload 409, foreign 404, wrong account 403, own tombstone 410 only. |
| Lifecycle and metadata | Actual persisted title/tags/status/revision/trash reflected; invalid tag or unsupported metadata version 503. |
| Lost response and rollback | First committed 201 headers observed then body intentionally abandoned; same operation 200, one original; actual SQL receipt failure 503, no original. |
| Resource limits | Unauthenticated/wrong-owner declared oversized rejected before body; authorized bad declared/streamed chunked limits 413; slow body elapsed 503, parallel admission 503, abort releases slot. |
| Logout race | Actual pending HTTP body is held, other identity request revokes token; completing upload fails 401 at transactional revalidation, no original. |
| Entitlement expiry | Account no longer lists paid capability; independent GET preserves exact retained original, new write 403. |

## Other actual tests and limitations

Native GHC 9.6.6 and PostgreSQL 17.12. Two exact final seeds
731711 and 148222: 45 Hspec examples and 300 generated property cases each,
prior identity HTTP groups plus additional concurrent/deadline/delivery
checks and seven new archive HTTP groups, separate recovery seed,
nine migration files, real 23-table fresh-cluster recovery, role/ACL/fingerprint
and original-owner proof; truncated recovery rejected. Strict compiler
with warnings-as-errors and compatibility/incomplete pattern warnings,
negative unchecked identity constructor and unexported low-level
transaction helper probes, Ormolu 0.7.2.0, nine contract schema tests,
shell syntax pass.

During development one partial-upload synchronization test failed to observe
the held slot, and a later fresh-cluster startup failed without a preserved
startup diagnostic. Neither is counted as a pass. The slow-client test now
establishes a free slot, observes actual socket readiness and two busy
responses, and retries only a confirmed early 503; both exact final reruns
passed all gates including fresh-cluster recovery. No database or policy
checks were removed. The target GHC9.10.3/Stack LTS24.71 CI passed on the exact commit above.

No public BFF, actual browser cookie/session-bound CSRF, trusted proxy/source
metadata, real mail provider or service access policy, deployment, actual
device tests, Sync cursor, listed archive pagination, metadata mutation,
purge, billing or LIVE is enabled. The old frontend remains untouched;
actual BFF integration must retain explicit confirmation rather than
automatically redeeming link fragments. A future complete test-suite
reorganization remains CQ-013; HTTP scenarios are already split by domain,
without rewriting existing Hspec coverage.

## References consulted

- [Servant API types: Raw](https://docs.servant.dev/en/latest/tutorial/ApiType.html):
  mount a WAI application at an explicit static route for the controlled
  HTTP boundary; actual pinned versions compiled locally.
- [PostgreSQL 17 explicit locks](https://www.postgresql.org/docs/17/explicit-locking.html):
  shared/exclusive owner lock ordering and concurrent revocation.

## Code Quality Guide §18

| Criterion | Evidence/status |
| --- | --- |
| Current source/contract | Exact T01 source, complete guide, OpenAPI/auth/error/adapter contracts and response schemas checked. |
| Scope/reason | Actual missing full HTTP vertical path; no ancillary features. |
| Names/format/types | Named transport, account/read model, explicit SQL, typed metadata, errors, strict formatter/compiler. |
| Abstractions | One actual shared transaction boundary and concrete resource slot; no speculative framework. |
| Module boundaries | Identity verifies; entitlements authorize; Writing archives; domain model and HTTP response independent. |
| Integrity/isolation/local flow | Real exact independent GET/receipt, replay, two owners, no WRITE/frontend mutation. |
| Errors/effects | Expected-account precheck, explicit response codes, transaction before receipt, SQL faults scrubbed. |
| API/migration | Wire schemas unchanged, additive 009, prior eight files immutable and nonempty upgrade tested. |
| Tested gates | Native HTTP, database, restore, strict/compiler/schema/format; exact target passed. |
| Security/privacy | Actual roles, revoked/expired credential, foreign, body/cancellation and logout race; synthetic only. |
| Risks | BFF/provider, full traffic limits, production operational/security/physical device review pending. |
| Documentation | Current read model/transport/quality backlog, this report; no release claim. |
| Diff/production | Bounded vertical slice and tests, no real data, service or cost. |

Next CQ-008 / BE-F01: signed, owner/epoch scoped frozen high-water cursor,
typed complete change events, bounded pages and snapshot recovery, only
after exact target CI. Frontend BFF/cloud adapter integration separately
reviewed, no production deployment.
