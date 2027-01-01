# Actual release candidate — what still blocks production

This is a release-critical worklist, not a feature wish list. The primary RC
must work across browser, trusted BFF, Haskell, PostgreSQL, package and
operations before any authorized public multi-user release. Do not equate
synthetic tests, a private package, real hosting, or physical passkey acceptance.

## Current release checklist (2027-01-01)

| Gate | Actual evidence / next mandatory acceptance |
|---|---|
| Backend full account RC | Exact59fd all five CI green, independently verified encrypted stage restore artifact18400978869. |
| Real browser auth/archive/credential lifecycle and paged original exit | Exact frontend1eabb / backend91017 ordinary22+/10− and lifecycle24+/11−, separate real virtual WebAuthn credentials and two-owner independently checked originals/downloads; exact optimized packaged web stage still separate. |
| Own other-session management | Remote de78e04c CI pending; actual local stage86+/70− and native52/0+28/0; actual frontend session list/revoke UI and physical device still required. |
| Durable backend identity abuse budget | Local actual private rate stage187+/572−, global600, subject caps, bounded HMAC counters; native regression/remote CI pending. Actual ingress connected-peer and pre-verifier/BFF failures, distributed fairness and operational policy not accepted. |
| Full account export | Exact59fd actual >50k and private NDJSON byte/category/footer and revocation cleanup; actual browser streaming/download, larger archive and explicit retention/tombstone policy pending. |
| Recovery | Second independently enrolled passkey demonstrated synthetically; owner must choose lost-all-keys recovery policy ADR007, actual physical devices and recovery test. No public reset. |
| Operational release | Exact private whole-web package with trusted TLS and isolated roles; owner-approved staging host and physical tests, offsite key custody and actual RPO/RTO, reviewed collector/alerts, source rate/rollout/rollback, retention and legal account lifecycle decisions. |
| Launch authorization | **NOT READY**: do not activate public signup, payments, LIVE, deletion or a production host; require explicit owner approval after the preceding gates. |

## Identity and recovery

**Working candidate:** genuine preauthorized initial onboarding, discoverable
authentication, namespace-exact bearer, independent verified original read,
targeted logout. Stage backend now has actual recent-UV action/target-bound
step-up, adding a second credential, targeted removal (last active credential
refused) and revoke-all. Actual frontend cryptographic vertical/lifecycle
must be accepted separately. The existing preauthorization grant is opaque,
single-owner, one-use and max 30 minutes; current native stage fixture
provisions it synthetically. No public registration, email, password reset,
automatic old-account link or operator takeover.

**Actual credential UX and next session UI:** authenticated list of **own active credential
identifiers and creation time, current-credential marker** only, via narrow
definer/entry capability. Never expose public keys, user handles, hashes,
token data, other owners or arbitrary selector. No fabricated device label or
last-used timestamp: schema stores only createdAt and revocation, with separate
session provenance timestamps. Display current credential and age, explicit
confirmation of exact target; last-key protection remains DB authority.
Credential removal and second credential actual browser lifecycle are verified; next own-session overview and other-session revoke uses separate opaque reference, no guessed device metadata.

**First real controlled onboarding:** owner-approved operator-only tool on the
authorized host, not a public endpoint. Immutable random owner/handle,
random short one-use grant delivered separately, hash-only persistence;
transactional account/grant creation, no existing owner overwrite or Alpha
link, explicit scope and audit event without secret. Test synthetic operation,
duplicate refusal and newer candidate rollback before real provisioning.
This alone permits a controlled pilot, not public signup.

**Public self-service/recovery acceptance:** choose and approve enrollment and
recovery policy first. Require at least one valid passkey enrollment plus clear
account ownership; rate limiting and abuse controls separate from the current
outstanding-ticket quota. Strong recovery via second passkey is first choice;
lost-all-keys recovery needs separately approved pre-enrolled high-entropy
one-use recovery material or other verifiable owner-held authority. Never
infer identity from supplied email/UUID, support ticket or payment; never
silently replace revoked key, disable UV, bypass authentication or access local
text. Recovery proof/challenges bound to owner/action, short expiry, replay
rejection, independent secret hash, bounded attempts, atomic new credential &
revocation of old authority after explicit recovery verification. Separate
recovery enrollment proof and policy; test wrong owner/expired/replay/concurrent
recovery and old tokens, retained originals, physical device and independently
controlled second credential. No actual recovery/public enrollment until
reviewed implementation and acceptance. Account deletion/retention/purge
requires separately approved legal/operator policy and explicit user intent;
do not erase real texts or allow public deletion now.

## Complete export, not just originals

The actual original-only v2 path now exports every retained immutable original
with bounded pages, byte-exact fragments, independent descriptor manifest and
signed completion even when paid entitlement expired. Legacy s1 continues
to freeze mutable lifecycle state and safely refuses >50k; neither alone is a
complete account export. Client must verify all returned fragments, count,
identity and chain, authenticate HMAC only server-side, write actual download
and compare independent readback. A completed original-only export must be
clearly labeled as such.

Required explicit inclusion/exclusion inventory from real persisted schema:

| Category | Export policy |
|---|---|
| originals | every retained owner-scoped exact UTF-8 bytes + immutable IDs/timestamp/hash |
| session_state | trash/title/tags/status/revisions/metadataVersion/extensions; consistent with same snapshot |
| refine_revisions | exact revision body bytes/hash/parent/createdAt; original remains separate |
| session_links | owner-scoped source/target/type, preserve references |
| accounts | only safe own account identifier/state, archive epoch/sequence and necessary user-visible metadata |
| entitlements | safe own entitlement/validUntil, never billing credentials |
| operation_receipts and changes | explicit safe user-relevant receipt/change fields, no generic raw JSON or hidden internal payload |
| purge/tombstones/legacy_map | explicit policy decision whether safe own historical metadata is included; never resurrect deleted original |
| search_projection, sync snapshot manifests/items, caches | derived/internal, exclude by documented rationale |
| auth_sessions, credentials, ceremony/proof/onboarding/recovery tokens, service keys | never export hashes, secrets, public-key material or raw authentication internals via user manuscript export; separately show safe credential record only as appropriate |
| local IndexedDB | independent local product export; backend cannot claim to include unsynced text |

For actual full account archive implement bounded stream of explicit allowlisted
rows from one consistent repeatable-read read-only owner-scoped snapshot,
short-lived 0700 private directory/0600 artifact, max bytes/records/time;
no unbounded memory or cross-request transaction, no partial user release.
Finalize manifest/category counts/hashes and verified download only after a
**fresh** normally authorized production bearer/owner/epoch check outside
the snapshot, fail closed on revoke/cancel/expiry/changed epoch and clean up.
Actual independent byte-exact parser/reconstruction, concurrent mutable
metadata/append/refine changes, >50k, foreign/expired paid entitlement,
resource/fault/cancel cleanup and retained data. No hidden secrets; legal
data access and retention scope separately approved. Current original-only
runtime is usable; do not mark completeExport PASS until this full category
contract and user download/recovery actually work.

## Operations and release

- Exact runtime/package CI plus integrated actual browser→Next→Haskell→PG
  passkey/WRITE/local Save/receipt/independent read/sync/logout and separate
  account. Physical additional passkey and authorized hosted TLS/ingress.
- Current stage metrics are redacted aggregate health, status/latency/admission/
  occupancy logs only; actual synthetic scoped bearer-role loss→503 alert and
  reconnect→Ready alert demonstrated. Real host collector/alert route,
  ownership, delivery drill and privacy retention approval still required.
- Independent encrypted copy with synthetic key and fresh restored exact
  original/role graph, then separate authorized owner-held offsite key/storage
  and whole-host loss recovery with actual RPO/RTO. No real data exported.
- Measured fixed-budget isolated load tests do not establish hosted capacity,
  production rate limits or user SLA. Real host read-only inspection, approved
  private stage and isolated fault/soak, rollback compatibility. No cost,
  live/public deployment or real data changes without owner approval.

## Exact latest release evidence and owner decisions (2027-01-01)

- Backend **06b987464340532c00086f02dbc242fee3ab7cea** all five actual CI
  green; [native/target/adapter](https://github.com/ambrecht/minimaltype-backend/actions/runs/53145241084),
  [Docker stage and independent encrypted restore](https://github.com/ambrecht/minimaltype-backend/actions/runs/53145241079),
  tested artifact18404716975; separate bounded dispatch and preverification
  budgets. Artifact expires 2027-01-08. Earlier exact optimized whole-web
  frontend55b9/backend91017 verified actual Chromium/Nginx trusted TLS/Next/
  Haskell/PG, ordinary22+/14−, credential+original exit24+/15−. Latest
  full account/session/bad-signature preverification actual integrated
  frontend pin is 06b987; exact whole-web acceptance still underway.
- Request-only account closure tested local9caf58b (511+/600−, full native
  exit0). The request remains cancellable under active account and genuine
  recent UV. It does **not** disable account, revoke access, delete user
  data, or satisfy deletion/retention. No browser/public activation.
- **Approval and access needed:** exact authorized server session/host,
  private trusted TLS domain/ingress and isolated stage budget; no public
  deployment or existing live-volume change. Read-only inspection then
  owner authorization of named private stage. Run exact tested package pair
  with real physical owner devices and independent second passkey, verify
  local texts/receipt/download, real alert collection and owner-held offsite
  encrypted restore with measured RPO/RTO and rollback. Existing synthetic
  proofs are not these physical/operational gates.
- **Owner policy decisions:** second passkey-only or reviewed pre-enrolled
  high-entropy offline recovery authority; no email/support reset or
  permissive fallback. Request-only closure can remain pending indefinitely.
  For actual reversible account quarantine, choose independently verified
  cancellation-only passkey lane (recommended) vs irreversible-to-user
  quarantine with explicitly approved recovery. Global deleting disables
  all namespaces, so no transparent same-owner legacy/Alpha shutdown.
  Approve real retention/backup/tombstone/purge policy separately. No data
  destruction or legal deadlines invented.
- Before a public release, actual reviewed ingress/source admission,
  BFF proof-budget integration, physical auth/recovery, complete approved
  export scope, monitoring/DR/host/soak and release authorization remain
  mandatory. Isolated 2720-start tests are not a 24h soak, production
  capacity or SLA. No public signup, payment, deletion or LIVE enabled.

Search private candidate now locally verified: durable derived worker,
bounded own query/rebuild, actual two-owner isolation and independent
exact original/role/retry/restart. No public query or LIVE reader;
latest private UI acceptance and hosted capacity still required.
Current release branch remains NOT_READY. Actual whole-web package
against exact06b987 did verify full account downloads, session management,
pre-verification failed-signature charging and direct-peer ingress rate
control; closure/search are newer separate backend slices.

Private-test LIVE foundation separately verified actual local runtime,
explicit confirmed segment/consent/stop, owner-bound receipt, expiry and
cap; default off and no reader/SSE/public visibility. Real publication
consent, session binding, safe reader/moderation, export and retention
policy remain blocked. Current exact search backend f458 all five CI and
artifact18406875463; latest LIVE local full regression verified, remote
CI pending. User decisions (actual host/private TLS/physical devices,
lost-all-keys recovery and retention) remain prerequisites to pilot and
public launch, regardless of synthetic gates. No production activation.
