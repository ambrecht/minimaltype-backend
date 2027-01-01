# Private candidate credential lifecycle v1

The seven additional exact POST routes at `/internal/v1/prod-entry/` require
the existing entry scope key and actual IPv4 loopback/entry Host, one current
production Authorization Bearer, canonical JSON, no browser/forwarded headers
and no query. The original five entry-only routes still reject Authorization.
No public binding or user-selected owner/token digest. BFF must check same
origin, session-derived CSRF, explicit action/target, exact challenge/RP ID/
origin/UV/credential/userHandle and signature using a vetted WebAuthn library.
These Haskell and SQL transitions consume verified results; they do not
independently verify the signature.

| Path suffix | Exact JSON fields | Success |
|---|---|---|
| stepup/challenge | binding, action, targetCredentialId | 201 {challenge} |
| stepup/credential | binding, challenge, action, targetCredentialId, credentialId, userHandle | 200 existing credential metadata DTO |
| stepup/complete | binding, challenge, action, targetCredentialId, assertion | 201 {accountId,proof,expiresAt} |
| add/challenge | binding, proof | 201 {challenge,userHandle} |
| add/complete | binding, proof, challenge, credential | 204 |
| remove | binding, proof, targetCredentialId | 200 {revokedSessions} |
| revoke-all | binding, proof | 200 {revokedSessions} |

Action is exactly add-credential, remove-credential or revoke-all; target is
null except remove's canonical credential ID. Binding and challenge remain
canonical 32-byte unpadded Base64URL (43 chars); proof is fresh independent
48-byte opaque server-generated value (64 chars), stored only as
domain-separated hash. Assertion and credential shape are the existing
entry schema; exact verified prior counter/flags CAS and UV=true required.
Proof lifetime at most 2min and never exceeds original challenge/current
session deadline. Keep proof and binding server-side or sealed HttpOnly state,
not browser JS/storage. Add assignment one ticket per proof; completion
consumes both atomically. Remove cannot remove last unrevoked credential,
revokes only targeted unambiguous production sessions. Revoke-all revokes all
unambiguous production sessions for this owner; local originals untouched.
401 invalid/replayed/expired proof/token or wrong action/target; 403 wrong
scope; 400 malformed; 503 unavailable. Never clear current cookie on uncertain
outcome; recheck current account. The same stage entry login explicitly
inherits separately limited genesis_prod_lifecycle_api; existing entry role
alone still has five previous functions; old bearer/archive roles no lifecycle.
No self-service first onboarding, recovery, account deletion, export expansion
or public activation. Physical key/passkey acceptance and actual BFF lifecycle
WebAuthn vertical remain separate.

Native candidate smoke `python3 test/production-candidate-smoke.py --lifecycle`
uses two owners, 5 returned production bearers, creates a second credential,
logs in with it, targeted remove, last-key denial, revoke-all, and independent
other owner's read. Independent SQL checks 3 credentials (one revoked), 4
step-up grants/3 consumed, one add intent, exact archive/receipt/state/change,
and active/revoked bearer hashes. Trusted-results fixture, not signature proof.

## Own active credential selector (private runtime)
GET /internal/v1/prod-entry/credentials, exact existing entry scope and current
production Authorization bearer, empty body/query/no Content-Type. Success
200 {credentials:[{credentialId,createdAt,current}]}; only actual active
credentials for the account bound to this live production session, one exact
current-key marker, creation timestamp from DB. No owner selector, user handle,
public key, raw token, guessed label/last-use or foreign credentials. 401
invalid/expired/revoked current session; 503 overflow (>100) or unavailable,
never silently truncate. BFF user-facing selector must use returned exact ID
and explicit confirmation; last-key refusal remains DB authority. Machine
contract: internal-production-lifecycle-v1.schema.json.
