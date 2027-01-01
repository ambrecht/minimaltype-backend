# GENESIS production-readiness handoff — 2027-01-01

## Decision

**Private, independently testable release candidate; public production
NOT_READY.** The current backend development branch is separate from main,
Alpha and the original restore branch. No deployed service, real user,
production database, paid resource, public registration/payment/LIVE or
data deletion was changed. Do not confuse a successful synthetic package
with hosted or physical owner acceptance.

This is the concise handoff; canonical detailed evidence remains in
[PROGRESS](PROGRESS.md), [readiness.json](readiness.json),
[RC release blockers](RC-RELEASE-BLOCKERS.md), [acceptance criteria](ACCEPTANCE_CRITERIA.md)
and [private-stage runbook](../../deployment/production/WEB-STAGE-RUNBOOK.md).

## Exact verified whole-web package (the practical owner pilot starting point)

| Component | Exact evidence |
|---|---|
| Backend runtime source | `06b987464340532c00086f02dbc242fee3ab7cea`, all five backend CI green |
| Backend stage package | [artifact18404716975](https://github.com/ambrecht/minimaltype-backend/actions/runs/53145241079/artifacts/18404716975), 47,450,004 bytes, SHA256 `06daad86f192cc61e289c73d75e979045d68a47ef4a94a75e488522f52b866dd`, expires Jan 8 13:40:56 UTC |
| Actual optimized frontend | `141c18c6a5ac088504686b441ba945d03c8e728f`, [artifact18405400361](https://github.com/ambrecht/minimalType/actions/runs/53146889840/artifacts/18405400361), 426,178,716 bytes, SHA256 `31b85318ff6ec29532bc4c4e07b7ee21270b06bcbdca6a5e3a03bb93f3fb7fe2`, expires Jan 8 13:50:16 UTC |
| Full frontend regression | `a548766328ece89a7e82e9ebc4fcf4568632ca16`, [CI53147421774](https://github.com/ambrecht/minimalType/actions/runs/53147421774): 903/903 units, strict TS/lint/build, 48/48 cross, 209/209 release, 89/89 A/B, gate-off and preview. Test-only SW correction; exact runtime source matches the optimized package. |
| Frontend handoff | [d27ca4888 source/runbook](https://github.com/ambrecht/minimalType/blob/d27ca4888c9165293bd51655bd41e037bda730c0/tools/prod-bff/STAGING-RUNBOOK.md) |

Actual optimized private whole-web CI [53146889840](https://github.com/ambrecht/minimalType/actions/runs/53146889840):
two fresh independent PostgreSQL fixtures, actual Chromium, trusted synthetic
HTTPS Nginx/Next/Haskell/PG, actual passkey and local WRITE/Cloud original
receipt, independent byte/hash read, logout/reload/relogin preserving local
texts, two separate credential/device-like virtual authenticators, selected
other-session revoke, last-key denial, revoke-all, both account NDJSON and
original-only downloads, signed assertion rejection and same-minute actual
preverification budget witness. Ordinary23+/15−, enriched31+/19−. Verified
direct source-peer rate limiting despite spoofed XFF and benign recovery.
Independent original/receipt/change/owner/bearer results and cleanup, not
physical passkey or real hosted TLS acceptance. Native frontend integration
ordinary22+/10− and enriched30+/14− also repeated successfully on exact pin.

Artifacts expire; a fresh rebuild must be honestly reverified if an exact
artifact is unavailable. Never substitute a floating latest image or an
untested pair. Newer backend-only closure/search/default-off private LIVE/
mock billing slices are **not** a new accepted whole-web pair.

## Backend-only additional evidence

- Request-only account closure: `8948c69366ff439973a3cc7bc10f96d573137751`
  all five CI green, [stage artifact18405147124](https://github.com/ambrecht/minimaltype-backend/actions/runs/53147365669/artifacts/18405147124).
  Explicit separate recent-UV request/cancel, both owners remain active.
  This is not deletion, quarantine, credential revocation or account
  recovery. No authorized product-level browser closure UX yet.
- Derived worker/search: `f45868448ee1fcd0942f6923408b6e43b44d80ea`
  all five CI green, [stage artifact18406875463](https://github.com/ambrecht/minimaltype-backend/actions/runs/53149534769/artifacts/18406875463).
  Actual private search worker separate SCRAM and owner scope, bounded
  candidate query/rebuild, retry/exhausted job and durable stop/restart,
  originals unchanged. No public UI, hosted search capacity or full
  phrase semantics.
- Default-off private-test publication foundation: `efa40a7bacd74a4b96ca1da5546454fd62b08ea3`
  all five CI green, [stage artifact18407039349](https://github.com/ambrecht/minimaltype-backend/actions/runs/53152651918/artifacts/18407039349), exact local full native and 619+/627− actual stage, 29+/21−
  default-off actual stage. No public reader, SSE, visibility or transmission.
  Artifact 47,549,210 bytes SHA256 `c349ee2bfdfea4529de1c31b1d21f38ad35d7491a62b5175fd0b904f0660cb0e`.
- Final local mock billing implementation `25fe84abc9143c373e931b5283f4251008a656c1`: actual stage 65+/38−, preceding full stage 619+/627−, 29 migrations repeat-safe, four restricted SCRAM roles and independent restore. Full native/format/source/schema/MVP exit0, 52/0 and 28/0, 2720 paced logical/904 exact durable independent originals, frozen50,106/fresh50,107 originals/525 pages, full account prep6382ms/verify1540ms. Exact test-only source plus signed raw
  event/clock, two owner source-bound mapping, monotone version, exact
  idempotency/reconciliation, revoked/expired cloud access while retained
  originals and export remain usable. No real provider/public webhook,
  payment, identity linkage or price/retention policy. Exact remote result
  must be recorded before synthetic mock billing is marked accepted.

P0 synthetic data/auth/tenant/recovery preparation is extensive: 100
distinct ordinary and 100 production-provenance synthetic owners, exact
cross-owner and conflict probes, same-op receipts, transaction rollback,
connection reuse and namespace isolation, real bounded pool/admission
and role fault/readiness recovery. These are not 100 simultaneous accepted
users or physical devices. Measured 1/4/10/25/50/100 offered burst and paced
2720-start tests under unchanged caps documented; no capacity/SLA
extrapolation. Exact >50,105 originals and complete allowed archive
categories independently exported and hashed, concurrent snapshot/refine,
expired entitlement and final revoke denial. Legal retention/tombstone/
legacy mapping inclusion and unsynced local archive separate.

## Remaining release-blocker decisions and gates

1. **Owner-approved private stage location/access.** Exact authorized host
   session, private origin/TLS and stage resource budget, no paid resources.
   Inspect actual current ownership/listeners/TLS/OS/DB/version/disk/network
   read-only; preserve real/live version and volumes. Authorize named fresh
   private stage creation only after review. Keep DB and two Haskell loopback
   listeners unexposed; optimized BFF shares namespace, ingress trusted TLS
   and direct peer controls. No Alpha/ordinary fallback, no real data.
2. **Physical owner device acceptance.** Real first and independent second
   passkey, real protected HTTPS browser(s), exact WRITE/save/Cloud
   independent read, offline/rejoin, logout/relogin preserving local text,
   session/credential authority reduction and export/download. Virtual
   Chromium evidence is not physical WebAuthn or user acceptance.
3. **Recovery policy.** Prefer independent second passkey. Owner chooses
   second-passkey-only vs reviewed pre-enrolled high-entropy one-use offline
   recovery code with separately specified custody/rotation/expiry/abuse.
   No email/support/payment/UUID reset, account reassignment or automatic
   old-token resurrection. Lost-all-key physical recovery remains unaccepted.
4. **Account lifecycle and retention.** Request pending/cancelled while
   account active. If real reversible quarantine wanted, explicit independent
   cancellation-only verified passkey lane recommended; global deleting
   disables all namespaces. No operator/user lockout policy invented.
   Approve actual deletion/purge, backup/tombstone/legacy and live-content
   retention/export, legal scope and user confirmation before real use.
5. **Operations and trust.** Owner-held offsite encrypted key/copy and actual
   independently restored whole-host loss drill with measured RPO/RTO;
   tested rollback/upgrade, authorized collector/alert route and real
   redacted alarm receipt, privacy retention, dependency scan/SBOM/provenance
   and actual host configuration review. Synthetic encrypted transfer and
   restore exist, not actual offsite custody or hosted DR. Preserve exact
   originals, local text and recovery rights.
6. **Capacity/soak.** Actual 24h isolated private-stage soak still NOT TESTED.
   Only after owner approves existing host resources and exact stable pair:
   use synthetic accounts/receipts, fixed approved resource budget,
   paced save/read/sync/export/recovery plus search if enabled, bounded
   arrival/deadlines/backpressure and no hidden retry, redacted aggregate
   latency/queue/CPU/memory/disk/readiness/DB roles, exact independent
   byte/receipt/sequence and cross-owner rejection. Stop on integrity,
   unexplained authority/data, resource or availability failure; report
   actual completed duration. No live/shared host load without explicit
   approval, no 24h claim from a short run or simulation.
7. **Feature release boundaries.** Real public signup, pricing/payment
   provider, overlapping entitlement policy, public LIVE consent/public
   visibility/reader/moderation/SSE/abuse, live export/retention and actual
   provider reconciliation remain separately gated. The mock billing and
   private-test LIVE foundations are intentionally not public products.
8. **Release authorization.** Only after exact target package/whole-web
   acceptance, real private stage and preceding owner decisions may the
   owner approve rollout. Source changes do not authorize a deployment.

Do not change gate counts by treating synthetic slices as complete real
production gates. No more detached product feature expansion; next
action is exact final CI, this dossier, then owner-controlled private
pilot decisions and operational/physical acceptance.
