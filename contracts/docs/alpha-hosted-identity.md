# Hosted Alpha service contract (ALPHA-01)

Status: internal BFF-to-Haskell extension, not a public browser API. Does not
change version 1 archive/account/receipt/cursor JSON models. The existing
synthetic magic-link laboratory remains separate. Deployment is release-gated.

## Trust boundary

The hosted executable is `minimaltype-alpha`, not `minimaltype-mvp-lab`.
All routes, including health/readiness, require exactly one
`X-MinimalType-Alpha-Key` containing the 64 lowercase hexadecimal characters
of a server-only, independent random 256-bit service credential, and exactly
one Host `api-alpha.ambrecht.de`. TLS certificate and peer verification occur
at the Vercel BFF and the authorized reverse proxy terminates HTTPS. The
container's plaintext HTTP listener is only available to that local ingress.
Never expose it directly to the internet. Forwarded/browser headers are
rejected at Haskell; the proxy must strip them. No CORS, redirects, cookies,
or frontend-controlled upstream URLs.

The BFF verifies WebAuthn cryptography with exact RP ID, origin, ceremony
challenge, owner and required user verification. It calls the identity
endpoints **only after** the appropriate verification. Haskell's challenge
and session store independently enforce a single owner, one-use registration,
one-use assertions, expiry and counter compare-and-swap. Haskell does not
verify WebAuthn attestation/assertion signatures itself; compromise of the BFF
service secret is equivalent to compromise of this trusted identity boundary.
Never expose that credential to JavaScript, the browser, logs, or build artifacts.

Migration 011 adds singleton alpha owner, credential, challenge and hosted
session provenance records. The only owner is provisioned offline in a fresh
isolated Alpha database, with explicit cloud_sync entitlement. No default
identity, automatic account creation, synthetic mail login, or admin fallback.
An ordinary legacy/magic-link bearer does not authorize even if it belongs to
the provisioned owner. Separate alpha_auth role inherits only the
genesis_alpha_auth group, never genesis_auth. All private manuscript operations
still cross the existing account/entitlement/operation-transaction boundaries.

## Internal routes

All identity request DTOs are strict application/json (same Content-Type
as the existing private API), maximum 16,384 wire bytes, maximum nesting depth
three, at most eight object keys or array elements. Unknown/duplicate keys
are rejected at every depth. No query parameters.

| Method / path | Request | Success |
| --- | --- | --- |
| GET /api/v1/alpha/credentials | no body | 200 ownerId and credentials array |
| POST /api/v1/alpha/challenge | register: purpose, challenge, bootstrapToken; authenticate: purpose, challenge | 201 empty body |
| POST /api/v1/alpha/register | challenge, bootstrapToken, credential | 200 accountId, accessToken, expiresAt |
| POST /api/v1/alpha/authenticate | challenge, credentialId, previousCounter, newCounter | 200 same grant |
| POST /api/v1/auth/logout | no body, bearer and X-Expected-Account | 204 |
| GET /api/health | no body | 200 process liveness |
| GET /api/ready | no body | 200 when both bounded runtime connections confirm active owner; 503 otherwise |

Credential shape: `{id, publicKey, counter, transports}`. id/publicKey are
canonical unpadded base64url strings, at most 2,048 / 4,096 encoded characters.
Counter integer in [0, 4294967295]; transports distinct array with allowed
WebAuthn transport names. Challenge is a canonical unpadded base64url BFF
generated random value with 43–128 characters (minimum 32 bytes). Bootstrap
is an offline operator-generated 64-character hexadecimal token and stored
only as SHA-256; same hash must be present at challenge issue and final
registration. GET returns only the provisioned owner and zero or one public
credential records; no token, bootstrap, counter mutation, or manuscript.

Challenge lifetime five minutes; owner grant budget 20/minute and at most
100 unexpired challenge rows, including consumed records. BFF may use
stricter limits. A denied/expired/replayed challenge, missing owner credential,
bootstrap mismatch, stale counter, and rate-denied request return 401 without
diagnostics. Wrong/missing service authentication or forbidden transport
headers return 403; malformed/unknown DTO, query, content-type, or method
return 400/405 as appropriate; too large is 413, busy/storage failure 503.
Error response is the existing error envelope, no token/body echoes. Every
response is no-store. No retry loop on authentication mutations.

The bearer is generated from 48 secure random bytes with canonical 64-character
base64url representation. Only its SHA-256 fingerprint is persisted. Deadline
is the existing fixed 168-hour effective expiry, revocable earlier. Zero
signature counters are permitted when both old/new counters equal zero
(authenticators without useful counters); otherwise new counter must increase.
A successful assertion updates credential counter, consumes the challenge,
records hosted provenance and issues session in one database transaction.
Concurrent assertions with stale counters cannot issue another grant.

Initial Alpha supports one owner credential. Synchronized passkeys may be
available on the owner's other devices, but independent credential onboarding
is not implemented. Offline recovery requires the operator, with explicit
approval, to revoke old owner sessions, remove the old credential and
challenges, rotate bootstrap and reset rate state atomically. Loss of the
credential does not affect local originals. No weaker email or password
fallback and no automatic account linking. Re-enrollment after offline
recovery must be tested before using it as a recovery promise.

## Private archive routes

Existing /api/v1/account, /api/v1/sessions, /api/v1/sessions/{id},
/api/v1/sync/pull and /api/v1/sync/snapshot contracts remain. Hosted transport
limits are reduced to 3,700,000 bytes for an archive request body and
3,800,000 bytes for each snapshot response, with 8 KiB snapshot envelope
reserve, because the Vercel Hobby BFF request/response limit is smaller
than the existing laboratory's 13 MiB / 16 MiB. Snapshot ordinals advance
only for complete records; no truncation. An oversize local original must
remain local and not be split or silently discarded. No automatic transfer
of older archives. Other planned routes remain unavailable.

REL-EXIT-02 candidate adds `GET /api/v1/export/snapshot` to the same owner,
service, admission and response-size boundaries, and explicitly to the Alpha
Nginx GET allowlist. It requires verified owner identity, not an active paid
cloud_sync entitlement. No synthetic grants, no anonymous export and no new DB
privileges. Ordinary synchronization and uploads remain gated. Update the
Alpha-only ingress snippet and matching BFF together only after deployment
approval; existing infrastructure and the old API remain untouched.
