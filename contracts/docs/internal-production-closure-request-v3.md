# Private production closure request (lifecycle v3)

An author can submit, inspect and cancel a **request**, not close or delete
the account. Account remains active; cloud access, existing sessions,
credentials and originals remain unchanged. No public activation or
operator execution endpoint.

Use the existing exact loopback entry service key and canonical current
production bearer. GET /internal/v1/prod-entry/closure, no body/query,
returns status none/pending/cancelled, accountRemainsActive true,
requestedAt and cancelledAt (UTC or null). Actions request-closure and
cancel-closure use normal recent-UV stepup with targetCredentialId null,
exact browser binding and genuine verifier signature/RP/origin/UV.
POST /internal/v1/prod-entry/closure/request accepts binding, proof,
confirmed=true; POST /internal/v1/prod-entry/closure/cancel accepts
binding and proof. 204 empty means committed request/cancel, never actual
deletion. Generic401 denial for invalid, wrong-action, replay, foreign,
duplicate pending or stale request; generic429/503 as existing. Before
claiming success in UI, independently fetch status and display exactly:
“Request submitted. Your account remains active. No texts were deleted.”
A canceled request can be submitted again only using a fresh challenge
issued after cancellation. One latest state row per owner, no invented
retention deadline. Existing v1/v2 schema files remain exact.

## Unresolved owner policy

Global accounts.state=deleting disables every identity namespace and
archive capability. Retaining passkeys is insufficient to authenticate
cancellation of deleting accounts. Option A: explicit irreversible-to-user
quarantine, separate reviewed operator/recovery cancellation and reject
legacy namespace overlap. Option B (recommended): independently verified
cancellation-only production passkey lane, exact owner/intent/UV and
one-use action; no ordinary bearer for disabled account, no resurrection
of old sessions, then reactivate only after successful owner confirmation.
Neither option is implemented or authorized. No real deletion, public
account closure, legal retention deadlines, backups/tombstone purge,
or lost-all-keys recovery until policy and tests are accepted separately.
