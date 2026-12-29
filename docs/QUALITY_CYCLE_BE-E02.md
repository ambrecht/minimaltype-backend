# BE-E02 — Bounded HTTP resources and reliability

**Base:** `5dcfe99f4b6a734c65533d7fa4b1aa85de933717`.
All three exact BE-E01 [CI jobs 52587405497](https://github.com/ambrecht/minimaltype-backend/actions/runs/52587405497)
passed (GHC 9.10.3, 45 Hspec/300 properties, HTTP and 23-table recovery).
The independent founder review prioritizes this limited hardening sprint before
sync. No production service, real user or mail provider is enabled.

## Reproduced defects

1. Repeated the actual synthetic slow-delivery test on the parent. The
   delivery callback held the identity database slot: an independently
   authenticated account GET could not proceed. Added assertion failed.
2. The OpenAPI audit found a concrete contract discrepancy: logout requires
   `X-Expected-Account`; the previous successful HTTP test omitted it. Added
   actual missing-header rejection test, reproduced failure (old 204).

Other findings were architecture limits, not claims of observed production
failures. The parent returned the connection after creating a Response
without covering its actual transmission; had no reconnect on broken
connection, no common DB statement/lock timeout, whole-HTTP admission or
readiness and controlled shutdown. Those are addressed within an isolated
server, not by introducing new infrastructure.

## Bounded decisions

- **HTTP lanes:** four concurrent identity requests, one archive/account
  request, reserved before body processing through the WAI response callback.
  Reject immediately with sanitized retryable 503, no application waiter
  queue. The dedicated archive lane covers both allocation and actual send
  of large responses; identity remains independent. Close early rejected
  uploads. Existing 4 KiB identity and 13 MiB archive body limits and
  four-second elapsed body deadline retained.
- **Delivery:** one separate nonqueueing delivery slot reserved before
  admission. If busy, no challenge or rate budget is consumed. Commit
  request/challenge, release DB, then run synchronous injected delivery
  outside the identity slot with two-second elapsed timeout. A failure or
  ambiguous delivery returns scrubbed 503 and retains the committed rate
  reservation; no automatic retry, refund or external messaging system.
  Real provider failure/timing uniformity and trusted client-IP derivation
  are separate release gates.
- **DB reliability:** one explicit reconnectable connection per dedicated
  role, no generic pool. A cached connection is probed; an exception or
  cancellation discards it and returns the slot empty. The later explicit
  request connects again; never transparently replay a transaction whose
  commit outcome may be unknown. Each new connection gets statement_timeout
  4s, lock_timeout 1s, idle_in_transaction_session_timeout 5s. The isolated
  guarded connector has connect_timeout 3s. These are bounded lab values,
  not a production workload/network SLA.
- **Operational boundary:** separate loopback health and readiness probes.
  Health is process-local; readiness checks both role connections and rejects
  unavailable/busy with 503. Actual Warp lab listener admits no more than
  16 accepted sockets including incomplete headers, network progress timeout
  5s, graceful shutdown 5s, test waits at most 7s. No production listener
  or firewall/TCP backlog configuration change.
- **Contract:** canonical expected-account header required for logout, missing
  400, valid wrong owner 403 before revoke, correct 204, invalid token 401.
  Same helper also used by sessions. No OpenAPI schema/path/status or DB
  migration change. Actual HTTP helper audits every declared tested product
  exchange against the one OpenAPI source: path/method, statuses, media
  types, request headers/body/schema for successful calls, response
  schemas on success/errors and no-store. Six implemented operations
  succeed and 19 planned operations are explicitly refused. Manually
  streamed/aborted transport tests separately inspect their status and state.

## Actual verification

Native GHC 9.6.6, PostgreSQL 17.12. Two exact final seeds 731711 and 148222
each run 45 Hspec examples and 300 generated property cases, existing
identity/archive HTTP regression scenarios, additional real reliability and
contract tests, selected recovery seed, all 9 immutable migrations, actual
23-table fresh-cluster restore (roles, schema, ACL, row fingerprint and
original integrity; truncated restore rejected). Strict warnings, negative
identity and transaction construction checks, pinned Ormolu, nine schema
tests and shell syntax are included.

- Slow captured delivery held by an explicit marker: independent verified
  account GET completes; extra delivery refused without debiting rate
  allowance; original request continues on release. Actual delivery timeout
  and subsequent slot reuse; existing five failed requests consume the
  address allowance and sixth is generic 202.
- Four incomplete identity bodies occupy the lane; fifth receives 503,
  independent verified account GET succeeds, abort releases admission.
- Two-million-NUL synthetic original creates a roughly 12 MiB JSON response.
  A deliberately stalled receiver starts 200, concurrent full read returns
  503 while the first is transmitting, socket abort releases lane.
- Actual terminated role-specific idle connection, role temporarily cannot
  log in: readiness 503 twice, liveness still 200; restore synthetic login
  role, later request reconnects and reads the real verified account.
- Actual competing owner lock causes bounded 503, no write, explicit retry
  succeeds. A fixture deliberately delays receipt insertion beyond the
  statement timeout: 503, original rolled back. Terminate named isolated
  app connection during a real lock-waiting archive transaction: 503,
  no original, next explicit retry reconnects and archives once. No
  automatic server replay.
- Sixteen open incomplete-header sockets bound actual listener admission,
  extra rejected; capacity returns after close. Controlled Warp shutdown
  while an incomplete HTTP client is open completes within the test deadline.
- No missing/mismatched expected-account logout can revoke the credential;
  actual correct logout and independent token isolation.
- OpenAPI audit derives the rules from the approved single contract; no
  invented paths, response defaults or extra schema. All six implemented
  operations exercised with successful and error responses; 19 planned
  operations refused. Existing exact archive/replay/hash/owner, expiry,
  logout-in-upload, backup/restore and data isolation tests retained.

The ordinary executable remains health-only; only the separate synthetic
HTTP binary constructs the private API and operational listeners. All
fault injection, role login changes, artificial slow receipt trigger and
captured mail are isolated disposable fixtures. No production data or
infrastructure. Exact candidate CI on the locked target remains mandatory.

## Open release gates

Production BFF/TLS/CSRF, per-client trusted network metadata and provider
delivery/durable retry, aggregate production proxy/TCP and bandwidth limits,
real workload-based capacities, network partition/TCP timeouts, deployed
readiness monitoring and shutdown wiring remain unverified. A failed
connection may have committed; callers must preserve and retry the same
idempotent archive operation, never infer success from 503. No automatic
retry for mail. CQ-013 Hspec suite modularization remains open; HTTP
reliability/contract cases now have their own files.

## Sources actually consulted

- [PostgreSQL 17 client connection defaults](https://www.postgresql.org/docs/17/runtime-config-client.html):
  statement, lock and idle-in-transaction timeout semantics.
- Actual pinned Warp 3.3.31 API verified in native GHCi and socket/response
  lifecycle reproduced using the actual listener. Exact target CI required.

## Code Quality Guide §18

| Criterion | Evidence/status |
| --- | --- |
| Current source/contract | Exact E01, guide, all OpenAPI operations and auth/error/sync contracts inspected. |
| Scope/reason | Two actual reproduced defects and named reliability risks. |
| Readability/abstraction | Small concrete single-slot lifecycle, lane permits, named delivery phases; no generic pool or framework. |
| Boundaries | Separate identity/archive/delivery and WAI response lifetime. |
| Integrity/isolation/local flow | Real fail/rollback/retry, exact originals/restore/owner checks; no frontend change. |
| Effects/errors | Typed scrubbed failure; no automatic replay/refund; bounded cancellation and cleanup. |
| API/migration | Required logout precondition restored; no schema or migration change. |
| Tests | Native/HTTP/recovery/compiler/schema/format gates; exact target pending. |
| Privacy/security | No real data/secrets, synthetic error/peer/role/connection tests. |
| Limits | Actual service/proxy/provider/device/operational release separately gated. |
| Documentation | Current status distinguished from historical reports; backlog and this report. |
| Production | Unchanged; no costs or deployment. |

Next BE-F01: typed changefeed and integrity-protected account/epoch/frozen
high-water cursor after exact target verification. Snapshot/recovery BE-F02
and private frontend integration BE-F03 follow separately.
