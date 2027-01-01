# Recovery policy proposal — owner decision required, not implemented

Production recovery is an authority change, not a writing feature. The
instrument remains local-first; no Cloud account operation may erase or
inhibit existing local texts. Current candidate has real production
authentication, controlled one-use *initial* stage invitations, recent-UV
step-up, adding another passkey, own active credential selector, targeted
removal, last-key protection and revoke-all. Actual physical-device
acceptance remains separate. Current SQL deliberately cannot reuse
initial-onboard grant after a credential has existed; no public signup,
lost-all-keys recovery, email reset or operator takeover.

## Recommended policy

1. **Second independent passkey first.** Offer voluntary enrollment while
   signed in with recent UV, preferably physically independent device or
   security key (a synced passkey is not necessarily independent). Explain
   last-key removal cannot proceed without another active credential. User
   tests both actual devices; no forced registration for local WRITE.
2. **Optional pre-enrolled high-entropy one-use offline recovery secret.**
   Consider only after owner approves this additional bearer authority.
   Generate 32+ CSPRNG bytes with canonical Base64URL representation and a
   separately domain-separated hash/optional independently controlled
   recovery-key HMAC. Show once with private offline print/download and
   explicit warning: possession allows account recovery, so keep physically
   secure; server never persists raw value, logs, emails or stores it in
   browser JS/localStorage. No fake guarantee against theft. A recovery code
   is not a passkey, signature proof, short human password, or proof of
   identity by itself. User chooses whether to enroll; no hidden mechanism.
3. **No enrolled means, no silent reset.** Without another active passkey
   or valid pre-enrolled offline recovery material, do not infer ownership
   from email, UUID, support inquiry, payment, device name or old archive.
   Local texts stay available; export remains usable locally. Any alternate
   identity proof policy is a separate reviewed owner decision, never an
   operator improvisation.

Decide with owner before implementation: whether lost-all-keys code alone
is acceptable; whether extra out-of-band delay/approval is required;
recovery expiry/rotation policy; use of notification without exposing
manuscripts; separate offsite recovery-key custody and operational audit
retention. A code can be stolen; stronger independent passkeys are preferred.
No public reset activation merely because synthetic tests pass.

## Small implementation once explicitly approved

Separate production-only additive schema/contract and NOLOGIN lookup/issuer
scope, no new privileges to archive/ordinary/Alpha roles.

- Enrollment requires an actual authenticated production bearer, recent
  verified UV proof bound to owner/session/action/browser (recovery-enroll
  distinct allowed purpose), and owner lock. Generate secret in trusted
  server, persist only independent digest, one active unconsumed per owner,
  explicit created/expiration/replaced/consumed state, immutable owner/hash,
  atomic one-use enrollment proof and old-code invalidation. Do not put
  backup code in session bearer store, onboarding grant table, or UI state.
- Recovery request with *pre-enrolled* exact high-entropy secret over trusted
  same-origin TLS BFF only; no owner selector. Anonymous generic responses
  for unknown/used/revoked/expired code with independent per-code/source/
  global quotas, bounded challenge and attempt state, no enumeration or
  raw recovery secret in DB/telemetry. Short-lived browser-bound challenge;
  verified exact RP/origin/UV/attestation/registration has independent
  cryptographic verifier proof. Initial onboarding and ordinary login
  cannot consume recovery proof. No fallback to generic auth.
- Atomic finalization under owner lock: revalidate exact immutable recovery
  state/challenge/purpose/browser/expiry after waits, active owner and
  verified new globally unique credential, consume exactly once, insert new
  credential, soft-revoke old production credentials and all unambiguous old
  production sessions (owner scope only, Alpha/ordinary/foreign unchanged),
  mint fresh server-generated opaque bearer/hash marker post-commit. No
  account reassignment, old credential resurrection, original/state change,
  hidden email reset or automatic replay after ambiguous response. Strong
  notification and explicit new recovery enrollment only if policy approved.
- Recovery code replacement requires normal live recent-UV authority;
  old code revoked atomically, raw new secret shown once; if release fails
  after commit, repeat authenticated enrollment rather than recovering raw
  material. Do not rely on code hashes for human-authorship claims.
- Self-service new-account creation is a separate gate: controlled invite
  stage first, then reviewed spam/abuse/rate/eligibility and no forced paid
  registration/local-text transfer. No real payment or public release until
  product owner explicitly approves.

## Acceptance

Actual isolated cryptographic BFF/native tests with first and second
independent synthetic/physical passkeys; own recovery enrollment, rotation,
wrong/foreign/expired/used/replayed code, same-code concurrency exactly one
new authority, revoked/deleting owner, duplicate credential/token collision
and transactional rollback, no old or foreign bearer, exact original/
receipt/state/metadata/export preserved, no raw code in logs/localStorage/
diagnostics. Test actual physical second-device and lost-all-keys recovery
using only synthetic account until release. Verify rate/abuse/monitoring,
backup and offsite custody; owner acceptance of threat/custody policy.

**Blocked:** actual owner-approved lost-all-keys/reset policy, recovery code
implementation and public self-service/recovery acceptance, account deletion
and retention. Do not mark production authentication/lifecycle complete.
