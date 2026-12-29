# BE-D03 — Private HTTP identity transport and scanner-safe test confirmation

**Base:** `635deebbadf36ebb8f49b22ab439fc4a7f1e3683`.
Exact BE-D02 target CI [52571232414](https://github.com/ambrecht/minimaltype-backend/actions/runs/52571232414):
all three jobs passed, target 44 Hspec/300 property cases and 23-table restore.

**Exact target verification:** [CI 52582830376](https://github.com/ambrecht/minimaltype-backend/actions/runs/52582830376) passed all three jobs for 680fb1aaeffde650323471519023617170697646; actual GHC9.10.3, 44 Hspec/300 properties, seven HTTP groups and 23-table recovery.

## Scope and design

Previously the normal executable only served health; verified challenge and
revocation operations existed but were not exercised through HTTP. The new
`Infrastructure.HTTP.Identity` WAI application provides the approved private
backend API paths, **only exercised by a separate synthetic test suite**:

- POST `/api/v1/auth/login/request`: strictly decode one email field, admit a
  challenge using the existing identity transaction, pass an admitted envelope
  to a supplied delivery boundary, return empty 202 for valid known, unknown
  and rate-limited addresses.
- POST `/api/v1/auth/login/redeem`: strictly decode one token field, validate
  wire shape, redeem via the tested database transaction; return exactly the
  approved accountId/accessToken/expiresAt schema on success. A well-formed
  but expired, unknown or consumed challenge produces indistinguishable 401.
- POST `/api/v1/auth/logout`: require valid private bearer and no body;
  authenticate and revoke via existing controlled identity capabilities.
- Non-POST requests cannot execute any of these operations. Query strings,
  duplicate/missing/wrong Host, cross-origin/direct browser or forwarded
  headers, cookies and fetch metadata are not accepted at this private lab
  interface. No CORS allowance is emitted. All responses are no-store with
  referrer and content-type protections.

The shared strict scalar JSON token decoder now also supports exactly one
required string field: duplicate decoded keys, nested objects/arrays, unexpected
members, invalid UTF-8 and trailing junk are rejected. The archive wire decoder
continues to require its six specific fields and has its original tests.
A 4,096-byte body limit checks both declared length and actual streamed chunks.
Oversized requests return 413 and close the connection.

One explicitly allocated identity-role database connection is used in this
isolated laboratory, guarded by a non-queueing MVar slot. Busy returns 503;
cancellation-safe release and typed SQL/IO failures are explicit. No arbitrary
request body, address, raw diagnostic, challenge or bearer goes into JSON
errors; opaque per-response request IDs and approved error/retry fields.
The capture adapter is test-only. No external delivery/queue or production
database connection/pool/reconnect mechanism is provisioned.

The precise browser/server boundary matters: the opaque token response is
private backend-to-BFF only. The actual frontend BFF is not implemented here.
A separate **test surrogate** uses a second loopback HTTP listener to demonstrate
the confirmation contract. Repeated GET/HEAD return a static non-mutating
confirmation page; an explicit POST with the exact synthetic browser Origin,
same-origin fetch metadata and JSON body is forwarded privately, the test
bridge returns a host-only Secure/HttpOnly/SameSite=Lax cookie with empty body.
Cross-origin POST is rejected before backend request. This is actual HTTP, not
a physical-browser cookie acceptance test or production BFF implementation.
The bridge is Python test code, not installed or used by the app executable.

No new versioned contract or database migration, no new dependency versions.
WAI, HTTP types, network, Warp, process and directory are already present in
the pinned native/target toolchains or standard package set; only explicit
component dependencies are declared. No frontend or live service is altered.

## Actual verification

Native GHC 9.6.6, PostgreSQL 17.12, pinned Ormolu 0.7.2.0. Two final
`scripts/run-native-lab.sh --randomize --seed 148222` and `--randomize --seed 731711`
runs: **44 Hspec examples, 300 generated property cases, seven real HTTP
acceptance groups, separate recovery seed, 23-table fresh-cluster restore**.
The actual Haskell identity transport is bound to an ephemeral IPv4 loopback
socket; the normal app binary remains health-only. The Python standard-library
HTTP tests use a private temporary synthetic capture, deleted afterward, and
guarded disposable database, with actual response schema validation.

Executed HTTP evidence:

1. Same empty 202 for legacy-known and unknown addresses; no account or access
   session created before redemption; synthetic delivery captured.
2. Malformed JSON, duplicate plain/escaped key, wrong scalar type, additional
   owner, invalid encoding, trailing junk, wrong media type, 4,097-byte declared
   and streamed/chunked bodies rejected. No delivery or identity effects.
3. Wrong host, Origin, cookie, fetch or forwarding headers and query strings
   denied; no CORS, error schema and retryability checked.
4. Three rounds of scanner GET and HEAD of confirmation page and backend
   redemption, counts before/after prove no account/identity/session or challenge
   consumption. Cross-origin POST denied. Explicit same-origin surrogate POST
   works once, cookie attributes and empty body verified; replay denied.
5. Actual private grant validated against approved JSON Schema, independent
   credential, no automatic legacy merge; malformed, unknown, consumed and
   database-expired challenges rejected; expiry failure leaves counts unchanged.
6. Injected synthetic delivery failure returns scrubbed 503; separate HTTP
   request while callback deliberately held after commit returns immediate
   retryable 503 instead of queuing; bounded release marker permits first
   request completion and subsequent slot reuse.
7. Rate-limited valid requests share generic 202 while capture count is bounded.
   Missing bearer rejected, individual logout 204, revoked token rejected,
   second account retains independent revocation access.

Existing native DB tests and the synthetic 23-table role/ACL/row fingerprint
recovery passed in both runs. Seven immutable migrations unchanged; checksum
and interrupted-migration/restore probes, owner-only byte-exact original and
receipt, corrupted backup rejection and actual health all pass.
Strict source compile initially reproduced unavailable hHost symbol in pinned
http-types, corrected to precise case-insensitive header literal. Final
`scripts/check-source.sh` includes the new test main with warnings-as-errors and
negative unsafe identity constructor test; Ormolu, nine contract schema tests
and shell syntax pass. No secrets or private manuscripts used.

Exact target CI passed on the commit above. This report does not
claim a production login, a real mailbox, TLS, physical browser or end-to-end
frontend session. Browser cookie behavior and full session-bound CSRF,
production service authentication, trusted proxy/source IP handling, per-IP
limits, delivery timing/no enumeration under failure, secure retry/queue and
connection recovery remain release gates. The synthetic caller rate key is
fixed to loopback; a real multi-user caller derivation and capacity test must
not reuse it. Active error delivery may differ in latency/status; do not claim
timing side-channel immunity. The single-slot cap bounds DB concurrency only,
not whole-server connection/body-rate load.

## References actually consulted

- [HTTP Semantics, RFC 9110 §9.2.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.2.1):
  scanner/prefetch-safe read methods must not spend credentials.
- [OWASP Forgot Password Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Forgot_Password_Cheat_Sheet.html):
  generic request outcomes, one-use expiry, rate limiting, secure delivery boundary.
- [OWASP CSRF Prevention Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html):
  origin/CSRF defense remains a production BFF requirement, not established by
  the test surrogate.

## Code Quality Guide §18

| Criterion | Evidence/status |
| --- | --- |
| Source and contract | Exact BE-D02 base, Guide, auth contract, OpenAPI and schemas reviewed. |
| Scope/reason | Actual missing HTTP transport; explicit private boundary only. |
| Names/format/types | Named request, redeem and logout steps, shared strict decoder; strict compiler and formatter. |
| Abstractions | Concrete WAI application, dedicated DB slot, one injected delivery callback, no generic pool/framework. |
| Module boundaries | SQL and identity domain unchanged; test-only bridge separate from normal executable. |
| Original integrity/isolation | Existing real archive/role/recovery tests pass; no changes to WRITE or real data. |
| Error/effect control | Strict bounded body, sanitized typed error, 202/401/204, caller scope, cancellation-safe slot. |
| Contract/migration | Existing endpoint and schemas used unmodified; no migration. |
| Executed gates | Local native, HTTP schema and recovery, strict compiler, formatter and schema pass; exact target passed. |
| Security/privacy | Actual HTTP denials, scanner no mutation, independent accounts/expiry/revocation, no real mail. |
| Risks | BFF, TLS, provider, proxy, timing, load, operational recovery remain open. |
| Documentation | Prior CI evidence and backlog updated; this report. |
| Review | Scoped HTTP codec/transport, test suite and runner only; no secrets or public service. |
| Production | Unchanged; no costs or deployment. |

Next CQ-007A: real private authenticated account and archive HTTP vertical
slice, verified expected-account header, typed exact receipt and original,
bounded strict request, entitlement/read-after-cancel and owner isolation.
Production remains closed until separate security/operational review and approval.
