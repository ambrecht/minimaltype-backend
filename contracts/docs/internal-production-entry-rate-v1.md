# Private entry abuse budget V1

Migration024 enables actual private stage entry canonical DTO admission only.
A separate committed RC budget transaction precedes all existing entry and
lifecycle domain calls; rejected/failed/replayed domain operations do not
refund the charge. The existing scoped, fail-fast connection pool/body limits,
credential proof, exact trust/owner/UV and transaction checks remain.

Global fixed UTC-minute budget600 canonical attempts including subject
refusals; per browser-binding24, presented credential48, exact currently
authenticated owner100, onboarding grant24. These are engineering stage
thresholds, not traffic/SLA/host capacity promises. Subject hashes are
domain-separated HMAC-SHA256 with a separate backend-only 256-bit
`prod_rate.key`; binding/grant values are already opaque digests, credential
ID and actual resolved owner are never written to rate counters or logs.
Unknown credential IDs have identical budget handling without credential
lookup; owner cannot be selected by caller, only scoped lookup of current
production token. No Nginx or BFF identity assertion accepted by Haskell.
No per-device fingerprinting. Entry secret rotation does not rotate rate key;
explicit rate-key rotation resets keyed budgets, aggregate cap still persists.

One immutable global row serializes all budget admissions and bounded
counter expiry. Exactly one retained minute of ephemeral counters. No more
than four new subjects per accepted global attempt (≤2400 rows). Exhausted
global or subject scope creates no new key; the only deletion resets expired
rate counters under this singleton lock, never user sessions/texts. Clock
rollback retains maximum observed epoch, fails closed when budget consumed;
forward time changes remain trusted DB clock assumption. Fixed windows
permit ~2× boundary bursts and global cap permits potential starvation.
Neither distributed ingress source rate nor abuse-proof public signup
is accepted. Role has no raw manuscript, auth, key or credential table rights.
The authenticated-owner SQL helper only exposes the owner of the actual
live bearer to the existing trusted lifecycle role; no lookup by credential.

Rate refusal is 429, no-store, exact `{"error":"rate_limited","requestId":UUID,
"retryable":true}`. No quota or existence detail; old success contracts and
their pins remain unchanged, additive error contract in
`internal-production-entry-rate-v1.schema.json`. BFF must preserve sanitized
429 for interactive feedback, never auto-replay a mutation. SQL/storage error
is existing generic503, not silently allowed.

## Network and browser-verifier protection still required

The backend receives only literal loopback trusted entry requests; using its
peer address or client-supplied X-Forwarded-For would conflate all writers or
trust unverified metadata. The selected private whole-web stage Nginx proxy
must rate limit using its **actual connected peer** (e.g. dedicated
`limit_req_zone $binary_remote_addr ...` and `limit_req_status 429`, bounded
connections/body/requests, separate ceremony path and archive paths), with
measured thresholds and explicit proxy/cookie/Origin handling. Do not enable
real_ip_header or a trusted proxy subnet until the actual ingress chain and
trusted peer are approved. Shared NAT/proxy and source fairness require
specific decisions. Do not log raw IP, credential identifiers, headers, body,
token or request query; production collector must preserve only aggregate
counts/latency and independently verify redaction. Locally malformed,
incorrect-key and cryptographically failed assertions that never reach
backend still need strict BFF/ingress admission; do not claim backend rate
gate covers them. Actual network rate, browser behavior under 429, distributed
abuse resistance, live host approval and capacity remain separate release
gates. No public activation or real user retention change.
