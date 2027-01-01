# Private production session management (lifecycle V2)

Additive migration 023 and existing trusted-verifier entry lane only. Existing
lifecycle V1 commands, schemas and all Alpha/ordinary runtime paths unchanged.
A production marker receives an immutable independent random 16-byte identifier
(PostgreSQL UUIDv4, 122 random bits), not its bearer, bearer hash or key. Owner +
reference unique; the target is not an authorization credential. Old production
markers receive a reference on the additive upgrade; no originals are changed.

- `GET /internal/v1/prod-entry/sessions`: exact entry scope key and current
  production bearer; no query/body/owner selector. Returns 1–100 live own sessions
  only: `sessionId` canonical unpadded 22-character Base64URL identifier,
  `credentialId`, `createdAt`, effective `expiresAt`, and exactly one
  `current=true`. No guessed device names, IP, user agent, raw bearer, hash,
  public key or userHandle. More than 100 live sessions fails closed (503),
  never silently truncates. No physical device identification claim.
- Existing stepup challenge/credential/complete routes accept additional action
  `revoke-session` with mandatory `targetSessionId` instead of
  `targetCredentialId`. Reject both fields, omitted/malformed reference,
  current session, foreign/unknown/expired/revoked/ambiguous targets.
  Actual WebAuthn RP/origin/challenge/UV/signature verification remains in
  trusted BFF; SQL checks verified-result binding/one-use/CAS/deadline.
- `POST /internal/v1/prod-entry/revoke-session`: exact current bearer plus
  bound `binding`, `proof` and `targetSessionId`. Owner-first locks plus
  exact current session, action, original consumed step-up ticket, live proof
  credential, and target row. Revalidate after locks, consume once and revoke
  exactly one still-live other production session atomically; 200 and
  `{"revokedSessions":1}`. Deny substitution/replay/stale authority with
  common 401. Logout current session via existing archive logout; no session
  lifetime extension or new bearer. Other owner and legacy namespaces untouched.
- V2 machine contract `internal-production-lifecycle-v2.schema.json`, with
  exact unchanged old V1 alternatives. BFF/UI/device and actual host acceptance
  remain separate gates.

## Deferred operational cleanup / rate gates

Current outstanding challenge quota constrains active tickets only, not retained
expired rows; current per-process admission is not distributed abuse protection.
Before public use design a separately authorized bounded maintenance definer,
owner-first locks and indexed expiry selection, small ordered batches (e.g.
100 at a time, explicit time budget), transaction recheck of exact expiry,
test cascade from expired auth session to production marker and ephemeral proofs,
and prove originals/receipts/state/change rows remain unchanged. Target-only
expiry may cascade its immutable intent and proof; add-registration assignment
must not disappear while its source proof remains valid. No cleanup operation
or retention policy is enabled by this work. Preserve revocation/incident
evidence for a reviewed fixed interval; don't silently delete actual user data.
Global+per-source/onboarding grant/credential/account rate limits need a
privacy-safe distributed design and actual overload testing, not fixture quotas.
Second independently enrolled passkey is available; lost-all-keys recovery
remains owner policy decision ADR007, never weakens current authorization.
