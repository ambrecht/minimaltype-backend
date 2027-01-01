# Private trusted verifier cost admission

`POST /internal/v1/prod-entry/verify-budget` requires the existing exact
IPv4 loopback Host, scoped entry service key ID/key, strict JSON bounded
body, canonical `binding` and `credentialId` only. No bearer, owner,
source address, Origin, cookie, forwarding header, route selector or proof.
Response 204 empty no-store only after one committed RC admission; generic
429 `rate_limited` and retryable true on exhaustion, generic503 on storage/
pool failure. No response identity, metadata, credential existence or quota
detail. No identity verifier or authentication bypass. The caller must
still execute all exact actual WebAuthn signature/UV/RP/origin/challenge
checks and scoped domain completion.

Use once per canonical browser registration, discoverable authentication,
step-up and additional credential verification after exact Origin,
CSRF, cookie/session/action binding validation and bounded parse, but
before SWA cryptographic/COSE or backend credential lookup. Presented
registration/credential ID is only a cost key (strict id/rawId equality
first); unknown/known equal rate semantics. Authentication failure does not
refund the charge. Never retry a verification mutation automatically after
503 or429. A lifecycle ceremony uses a fresh sealed per-action binding; it
can therefore change between ceremonies, unlike the ordinary binding cookie.
The presented-credential and global cost limits still apply; this is not
a persistent browser fingerprint or distributed client fairness guarantee. Cheap malformed/hostile origin/CSRF/cookie denial before a trusted
binding is available does not charge this endpoint; verified connecting-peer
ingress rate and BFF admission still required. Do not send untrusted XFF or
source claims.

Migration025 preserves existing dispatch lane (600 global, binding24,
credential48, owner100, grant24). Independent verifier cost lane300 global,
binding12, credential24 per fixed UTC minute. Stage hypotheses only, no
host SLA. Distinct HMAC domain using same backend-only rate key, no raw
credential/IP/bearer/owner stored. Per-lane singleton lock with current-minute
counter rows and no reset on clock rollback; only old ephemeral rate counters
expire, never text or identity records. Dispatch and preverify are distinct
cost budgets, so a successful browser verification consumes both kinds of
real work separately; no inference that the values should be summed as
unique users or one request. Domain lookup/completion continues to enforce
existing dispatch limits. Preverify cannot consume/reset dispatch quota;
dispatch cannot consume/reset preverify quota. Shared private fixed-lane
helper is not callable by runtime; only exact lane entrypoints. At most
2400 dispatch +600 preverify opaque subject rows. Independent window
starvation/boundary burst and actual network source fairness limitations
remain. No public activation or proof of physical device/user.

Machine request schema `internal-production-preverify-budget-v1.schema.json`;
429 response separately exact `internal-production-entry-rate-v1.schema.json`.
Existing pinned success DTOs unchanged.


Actual browser evidence (separate trusted CI label, not a proof by report
alone): `production-candidate-session-preverify-virtual` retains exact
six-grant/five-revocation, two-owner, credential/proof/target and original
integrity checks. It adds only `preverifyEvidence.minuteBucket` and
`failedChallengeSha256`. The latter hashes the canonical raw32 challenge
with exact domain prefix `minimaltype.prod.authentication-challenge.v1\0`.
A genuinely bad-signature attempt immediately precedes one already-intended
fresh valid login in the same observed UTC minute. Independent DB proves
that exact failed challenge remains authenticate-purpose, unused/attempt0,
issued in that minute, and current preverify budget has >=2 charges in the
same minute. Total independent session marker count/digests must remain six,
so no extra grant from failed attempt. No raw challenge/credential in report
or summary. Fixed-minute counters don't establish whole-run counts across
rollover. Malformed or untrusted preflight and network failures remain
ingress/BFF concerns.
