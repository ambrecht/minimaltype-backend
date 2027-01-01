# Development log

## GENESIS-PRODUCTION-0001 — 2027-01-01 (phase 0)

- Prior handover exact backend commit c85fa9f23dd506210a0762442f7546076241a3ef; untouched prior main/alpha/lab refs.
- Cloned clean dedicated local checkout of lab f2720797; read AGENTS/quality guide, current runtime and dependency/migration/role/contract/backup/CI/docs, relevant frontend Alpha BFF boundaries and prior exact CI. No local or remote uncommitted runtime changes.
- Reviewed all restore-only delta and historic green CI. New dev branch `genesis/production-readiness` from f2720797 and exact source CI commit `951a32c4c4462b0498355f3a5f0ca43a584eacd6` (two workflow allowlist edits, no runtime changes, non-force expected-SHA update). All prior refs preserved.
- New branch CI started: 53063108481 native/target/adapter, 53063108534 packaged. Native/adapter completed success; log inspection 52 Hspec / 0 failures, 400 property cases, 9 schema, SQL/HTTP/restore tests, exact fingerprint and roles on 27 tables, forced bind-collision retry. Target-stack/package in progress when this document recorded; must update evidence when complete. Local actual 11 manifest checks, 3 shell syntax, diff check and 9 schemas passed. No local native runtime toolchain; CI runs actual pinned Haskell/PostgreSQL.
- Created baseline, architecture, threat model, risk register, roadmap, acceptance criteria, test matrix, decision log and structured readiness. Independent read-only security/ops reviews incorporated. No source feature implemented, no production deployment/read/write/security/load probe. No actual host or device evidence; exact operations/physical gate blocked. No measured representative performance (do not claim capacity).
- Current P0 priorities [risk register](RISK_REGISTER.md): identity/trust/rate/session, tenant/security, actual host, bounded pool/health, integrity/three-device/export, DR/lifecycle/release/perf.
- Production gates 0 PASS / 5 FAIL / 2 BLOCKED / 12 NOT TESTED; scoped synthetic PASS in test matrix remains real evidence, not release acceptance.
- Rollback: no release to roll back; revert additive branch-only workflow/docs commit if necessary without touching alpha, lab or main. Next: finish exact CI, verify document read-back & source branch, review Phase0 with owner delegate, then first isolated TENANT-03 regression baseline before changing authentication or pooling; prepare ID-01/TRUST-02 ADR. Hold deployment/migrations on real data/irreversible actions.

### Phase 0 closing evidence — 2027-01-01 00:45 UTC

- On exact source 951a32c4c4462b0498355f3a5f0ca43a584eacd6, full native, adapter, target-stack and packaged CI green. Target-stack job 164312609047 inspected logs: target GHC9.10.3, 52 examples/0 failures, 400 property cases, 27-table canonical fingerprint restore; retained-original export. Package job 164312608646 inspected logs: actual packaged runtime migration re-run, authenticated readiness, anonymous rejection, restart and hash-verified independent restore; [candidate artifact](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108534/artifacts/18369793689) uploaded (7-day retention). No production deployment. Docs-only snapshot ca0852c7c5d651ab5ebb054784ea171cdda48a0a exact contents re-read (11/11 matches), original refs unchanged. Its own duplicate CI was in progress.
- Phase 0 baseline documentation and existing isolated gates verified; full production gate counts unchanged. Actual-host evidence remains blocked independently.
- Authorized next bounded P0: TENANT-03 regression only using 100 distinct isolated synthetic ordinary-account credentials, role/transaction context checks and foreign IDs/cursors/snapshots/receipt/rollback. This is tenant-scope coverage, not 100 simultaneous-user capacity or production WebAuthn.

## GENESIS-PRODUCTION-0002 — 2027-01-01 (TENANT-03)

Test-only candidate. Added `test/tenant_matrix.py`, invoked by existing `test/identity_http.py` in native/target runtime labs. 100 distinct UUID owner + independent token fingerprints provisioned ONLY via existing disposable ordinary-auth administrator/marker; actual ordinary restricted token lookup, HTTP routing, owner lock/revalidation, RLS and contract validation execute. Identical session/op IDs across all owners but different text; 398 originals incl two actual 101-record multi-page manifests; ring probes foreign expected IDs/path/operation/receipt/cursor/snapshot/export/logout, exact reads and own receipt retries. Direct app/auth role probes and transaction-local GUC rollback/commit reset; actual synthetic receipt trigger fails and next different-owner read must succeed; targeted logout leaves other identity valid. Independent DB original and receipt manifests + change counters must match exactly. No hosted Alpha bypass or identity implementation, no new role/permission, no runtime or migration changes, no concurrent-capacity claim. CI pending; no PASS asserted.

### TENANT-03 first exact test candidate — 2027-01-01 01:02 UTC

Exact commit 89e5c6bc781c108b73842633042651e8819e6c23 native [53064945641](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945641) test job [164318609457](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945641/job/164318609457) and locked target-stack [164318609420](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945641/job/164318609420) both logs explicitly PASS TENANT-03: 100 distinct ordinary synthetic owners; 398 exact originals and receipts; 1,200 negative scope/conflict probes; restricted role denials, transaction owner reset and actual receipt rollback verified. Of 1,200 probes, 900 are cross-scope attempts and 300 are idempotency-header/own-conflict/cursor-purpose checks. 100 distinct delta cursor donors; two account donors with real snapshot continuations used by all foreign recipients. Both native and target report 52 Hspec/0 failures, 400 property cases and 27-table exact restoration. Adapter PASS. Package [53064945590 job 164318609053](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945590/job/164318609053) PASS (migration repeat, authenticated readiness, anonymous refusal, restart, original-verified independent restore; [artifact 18371259613](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945590/artifacts/18371259613), 7-day retention, no deployment).
Independent security peer review found no execution/auth-bypass issue and recommended same-owner donor freshness to avoid an expiry false-positive. Existing maximum snapshot TTL 1h, delta lifetime 30 days; initial matrix actually passed rapidly, but strengthen explicit proof. Focused test-only follow-up now verifies both real donor tokens through snapshot AND export immediately before and after the rejection matrix, plus all 100 donor delta continuation responses after probes, unique fixture credentials and elapsed time (not benchmark). No runtime change or weakening. Exact next CI pending. Production tenantIsolation remains NOT TESTED until actual production identity and subsequent pool/role/public paths are verified; ordinary test lane PASS is not production entitlement or concurrency claim.

### TENANT-03 strengthened exact follow-up — fully verified 2027-01-01 01:15 UTC

Exact 744b341616d2e01154d99db00eb1fe4e3d095a4c: [53066416232](https://github.com/ambrecht/minimaltype-backend/actions/runs/53066416232) native [164323393367](https://github.com/ambrecht/minimaltype-backend/actions/runs/53066416232/job/164323393367) and target-stack [164323393227](https://github.com/ambrecht/minimaltype-backend/actions/runs/53066416232/job/164323393227) both actual logs PASS: 100 distinct ordinary synthetic owners; 398 exact originals and receipts; 900 cross-scope + 300 protocol/conflict probes; 100 live delta cursors and two live snapshot donors verified; role privilege denials, transaction owner reset and receipt rollback. Native elapsed 8.44s, target 8.60s; these are fixture suite durations, not performance or concurrency measurements. 52 Hspec/0 fails, 400 properties, 27-table restore; adapter PASS. [Package job 164323393404](https://github.com/ambrecht/minimaltype-backend/actions/runs/53066416266/job/164323393404) PASS (actual package migration/repeat, readiness, anonymous refusal, restart/verified restore) and [artifact 18372615697](https://github.com/ambrecht/minimaltype-backend/actions/runs/53066416266/artifacts/18372615697) uploaded 7-day retention, not deployed. Local signed snapshot pinned toolchain provisioned (GHC9.6.6 / PG17.12) and full same sequence also exit 0 on clean exact source; 13.88s fixture duration, 52/0, 400 properties, 9 schema, 27-table restore and isolated instance acceptance. Ordinary synthetic tenant baseline accepted in its scope; full production tenantIsolation still NOT TESTED.

## GENESIS-PRODUCTION-0003 — 2027-01-01 (ID-01/TRUST-02 storage-only)

- Reviewed W3C WebAuthn REC2026, current SimpleWebAuthn docs, Postgres role/definer docs, OWASP, NIST and Haskell verifier package compatibility; independent security review. [ADR-001](ADR-001-PRODUCTION-IDENTITY.md) chosen scoped identity/archive service authority and explicitly unresolved full verifier compromise; future independent native verifier spike, not home-grown crypto. Existing Alpha 011, BFF and ordinary runtime separate and untouched.
- Added additive migration 012, five new disabled identity tables, restricted separate NOLOGIN storage owner plus unused NOLOGIN API/lookup/issuer roles. Owner handles and credential bindings immutable, canonical binary credential length and allowed structural COSE metadata, BE/BS/counter constraints, finite TTLs and irreversible state, composite existing auth-session owner + credential owner references, no raw runtime table/function privilege or membership. No public registration, callable issuance/lookup, verifier, new routes or actual production role. No real data/schema/server change. [Internal storage contract](../../contracts/docs/production-identity-storage.md); future action-bound UV/secure recovery and verified-result transitions still open.
- Actual first local native test attempt failed before migration012 due two malformed single-dollar SQL delimiters in newly generated test harness. Corrected both to double-dollar without loosening requirements; independent peer verified delimiter issue and code scope. Full same sequence rerun on Debian13/pinned GHC9.6.6 PG17.12 exit 0, on base 744b341616d2e01154d99db00eb1fe4e3d095a4c plus exact tested code/test patch SHA256 a6441c4dc8abb357ca11465c43284b3df97efeb2f36723919174b7cdaa791e08. Migration 012 SHA256 4bd0e259bf95d08e7421a0cfe19a556e73d20cb6649f0330d82364a97faa8241.
- Test results: 12/12 manifest+ledger and idempotent repeat; nonempty prior Alpha/ordinary token-owner/credential/original canonical fingerprint equal pre/post; storage constraint and actual restricted role tests in original upgraded lab, separate fresh hosted synthetic cluster, and restored cluster. Exact canonical row counts/fingerprints/schema/owner/ACL restore across 32 tables (five new); all prior suites unchanged, collision test, strict formatter/compiler, 52 Hspec/0 fails, 400 properties, 9 schema, TENANT-03 100 owners/398 originals and receipts/900 cross-scope+300 protocol/conflict probes/100+2 live donors, standalone MVP instance concurrent startup/restart/foreign login/port collision cleanup. 14.20s fixture duration not capacity. No production host tests.
- Scope boundary: no actual ceremony acceptance or production session issuance (even privileged synthetic markers are fixture data only), no full multi-user auth, no public API, role/credential storage exact but transitions, quotas, WebAuthn actual verifier and BFF key split pending. New candidate exact Git CI pending; do not mark production auth or deployment PASS.
- Next: verify this exact storage candidate's native/target/adapter/packaged CI and migration provenance; then one bounded separate definer transition migration, real isolated replay/expiry/owner/handle/BE/CAS/atomic rollback/role and concurrency tests. No production upgrade or deploy without explicit gate. Rollback is development source revert; migration 012 not applied to any live database or previous branch; future real DB rollback requires separate reviewed additive/recovery procedure.

### ID-01 migration012 exact closure — 2027-01-01 01:34 UTC

Exact remote commit `e8a6d4c1348e4b5b46ee67c88be934b6c5db223b`: local independent full native sequence exit 0 on clean checkout, then exact CI [53068631977](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068631977) native [164330660516](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068631977/job/164330660516), locked GHC9.10.3 target [164330660229](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068631977/job/164330660229) and adapter all success. Logs explicitly verify 12 ledger/repeat and nonempty ordinary+Alpha previous-state hash; three passes of disabled storage role/constraint SQL (upgraded, fresh hosted synthetic and restored lab); exact 32-table canonical fingerprint/schema/ACL/role restore; 52 Hspec/0 fails, 400 property cases, 9 schema; TENANT-03 100 ordinary owners/398 originals+receipts,900 cross-scope+300 protocol/conflict probes and live donors, unchanged. Local 13.45s/native CI 9.01s/target 9.90s fixture durations, not capacity. Exact package [53068632033 job 164330660402](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068632033/job/164330660402) actual migration checksum/repeat, readiness, anonymous refusal, restart and original-verified independent restore PASS; [artifact 18371958933](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068632033/artifacts/18371958933) retained 7 days, not deployed. Remote 14/14 content readback verified. Existing Alpha/main/lab refs unchanged.
Storage-only step scope PASS; full production auth/lifecycle/tenant acceptance still incomplete and NOT_READY. Corrected two trailing documentation whitespace lines found after exact commit; no code or migration change. Next isolated migration013: explicit preauthorized initial onboarding only, two narrow NOLOGIN API definer entrypoints, owner+grant+challenge+binding/policy/handle/expiry checks, never self-service or public runtime, actual recheck expiry after lock and potentially blocking credential/session unique insertion, atomic grant+challenge+credential+fresh session marker with rollback on collision/expiry. Concurrent same challenge one grant and held lock expiry tests. Migration014 later discoverable authentication and verified counter/BE/CAS/provenance; no production login claim.

## GENESIS-PRODUCTION-0004 — 2027-01-01 (ID-01 preauthorized initial onboarding)

After exact storage012 full local/native/target/adapter/package green, documentation-only closure ref 8a4fb1b9ba85ed337eab04ee6284cac7ab0ae629 (duplicate native/target/adapter [53070225870](https://github.com/ambrecht/minimaltype-backend/actions/runs/53070225870) and package [53070225863](https://github.com/ambrecht/minimaltype-backend/actions/runs/53070225863) completed success). New migration013 is explicit preauthorized initial onboarding only, two scoped NOLOGIN identity API definer entrypoints and two private issuer helpers, no existing runtime member. No public registration, discoverable authentication, actual BFF verifier, production token lookup/context/recovery, production login or real account creation. Owner resolved from trusted existing grant digest, account lock then grant/ticket locks, fixed policy 1 and exact known handle/browser binding/purpose/grant/time, quota max4 outstanding owner tickets (not global rate proof), TTL ≤grant and ≤5 min. Globally unique immutable credential, allowed structural COSE metadata and BE/BS/counter checks. Fresh session hash and provenance marker atomic with credential and one-time grant/challenge consumption. Actual clock recheck after locks AND credential/session INSERTs; known expiry exception rolls back inner statement, unexpected token unique violation throws, no replay. Existing Alpha011 and ordinary runtime source/BFF unchanged, no role membership or network activation. [Internal contract](../../contracts/docs/production-initial-onboarding.md).
- Local full pinned native run first exit0, strengthened by independent reviewer to prove exact competing backend PID in pg_blocking_pids and transactionid lock, and record actual ordinary-vs-production baseline marker behavior. Full stronger run exit0: base 8a4fb1b9ba85ed337eab04ee6284cac7ab0ae629, code/test patch SHA256 b9b56a39d4d336beb74aff3bd8229285616509b3c708f43d465132f59048360d, migration013 SHA256 89f75aed60a9098a020f9be400b1212d3876edc72f4c99961ff2a4ecbb175b6a. Environment Debian13 pinned GHC9.6.6/PG17.12. Ordered 13 manifest+ledger/repeat and nonempty prior Alpha/ordinary canonical state preserved. Actual SQL constraint/role/transition tests on upgraded, separate fresh hosted synthetic and restored lab; 32-table exact canonical fingerprint/schema/ACL/role restore. Restricted role exact column permissions and no old/API raw access, old/helper EXECUTE denial, lock-only RLS account write negative.
- Actual one-use SQL positives/negative grant/owner/expiry/purpose/policy/handle/browser binding, duplicate credential and token collision rollback; valid retry after rejection. Two separate simultaneous PostgreSQL connections: exactly one credential/fresh hash-only grant/consumption. Deterministic two real uniqueness waits (credential and session token); waiter observed transactionid lock including exact blocker PID, actual database time exceeded expiry before blocker rolled back, no partial credential/session/marker/consumption. No real data. Full existing suites 52 Hspec/0 fails,400 properties,9 schema, strengthened TENANT-03 unchanged 100 ordinary owners/398 originals+receipts,900 cross-scope+300 protocol/conflict probes and live donors, hosted Alpha and standalone MVP instance concurrent lifecycle pass. 12.37s tenant fixture duration is not performance/capacity.
- **New explicit mandatory P0 NS-23:** existing generic ordinary SQL lookup still sees marked production tokens (synthetic baseline deliberately verified); Alpha rejects. Disabled role and no runtime binding mean no public path, but production must NOT be enabled until separate migration014 explicitly excludes production marker from ordinary lookup/context recheck/revoke while preserving legitimate ordinary/Alpha semantics; production requires exact marker, active account/credential and no ambiguous Alpha marker. Test actual scoped NOLOGIN lookup/context/revoke and rejection across namespaces first. Migration015 will add isolated discoverable challenge/auth BE/CAS issuance; real coordinated BFF crypto/runtime only after further gates.
- Exact result-commit CI pending. No production gates promoted to PASS. No live migration/data/security/load/deployment. Rollback: isolated candidate branch revert; never reverse live DB without approval (not applied).

### Exact migration013 closing evidence — 2027-01-01 02:00 UTC

Exact 1f7512de396bb459bd1a28cfc7ace4828a9b7559 locally re-run full exit0 and [native/target/adapter run 53071721181](https://github.com/ambrecht/minimaltype-backend/actions/runs/53071721181) all success (native 164340530485, GHC9.10.3 target 164340531001, TS adapter 164340531140). Inspected native and target logs: 13 migration hashes/repeat, prior Alpha/ordinary canonical state retained, real isolated verified-result onboarding, exact role/ACL, actual concurrent one-use grant and two expiry-while-blocked cases, 32-table exact canonical restoration, 52/0, 400 properties, 9 schemas, ordinary tenant baseline 100/398/900+300 live donors and hosted Alpha/MVP lifecycle. [Packaged run 53071721178](https://github.com/ambrecht/minimaltype-backend/actions/runs/53071721178/job/164340530578) actual package build/migration repeat/authenticated readiness/anonymous refusal/restart/original-verified independent restore PASS; [artifact 18373533807](https://github.com/ambrecht/minimaltype-backend/actions/runs/53071721178/artifacts/18373533807) retention through 2027-01-08 01:59 UTC. Exact remote 16/16 content readback. No deployed runtime or accepted production user auth. NS-23 baseline reproduced; mandatory separate 014 before 015 or runtime.

## GENESIS-PRODUCTION-0005 — 2027-01-01 (NS-23 isolated session namespace)

Migration014 replaces generic authenticate/session context/revoke bodies in place, preserving legacy owner/ACL and genuine ordinary/Alpha semantics; marked production tokens denied, ordinary scalar wrapper inherits table exclusion. New production-only lookup requires matching owner and live credential/account, valid stored/effective deadline, unrevoked token and absent Alpha marker. Dual marker denies both lanes. Separate scoped NOLOGIN context API check uses actual transaction-local owner and revalidated credential/account; production identity API lookup and targeted revoke under account lock with post-lock marker/owner recheck. Revocation of inactive/expired credentials reduces authority only. Exact new column grants, no runtime members, raw manuscript access, HTTP or Haskell runtime activation. [Internal contract](../../contracts/docs/production-session-namespace.md).
- Base exact 1f7512de396bb459bd1a28cfc7ace4828a9b7559, source/test patch SHA256 1ac006f310ebafc0a0781330d3f0f8d02f4b9948548ca60135f3604c188d7c6e, migration014 SHA256 45b937af5220bdde3a5705e790eb50d1e1731fa1acbb2bef2f6ed00a96e975ba. Independent security review of implementation found no static blocker; strengthened same-owner dual/Alpha, actual post-acquisition credential/account state change and rollback, sequential repeat revoke and constant lock-only account-update denial.
- Initial full local pinned suite exit0 on initial tests; strengthened local database suite actually passed in all three modes (upgraded, fresh hosted synthetic, restored), including actual onboarding-issued marked sessions only accepted in production lookup, old generic scalar/table/context/revoke and genuine Alpha preserved, expiry/effective deadline, revoked credential/session, deleting account, same-owner ambiguous marker, wrong owner, missing/malformed owner GUC, rollback/reuse and retained legacy tokens. 14 checksum/ledger/repeat, canonical old Alpha/ordinary state unchanged, 32 canonical tables restored, exact ACL/role restore. Actual runtime/lab regressions 52 Hspec/0,400 properties,9 schema, strengthened TENANT-03 100/398/900+300 live donors; isolated hosted Alpha still passes. The complete strengthened local sequence also exited 0 (including standalone MVP lifecycle/concurrent initialization); stricter constant-value lock-only update ran in fresh/restored modes; exact remote-clean rerun required.
- NS-23 historical isolated SQL FAIL now resolved in local SQL candidate scope only. Full exact candidate CI and actual Haskell typed context dispatch/owner lock/production APIs, WebAuthn and full end-to-end multi-user auth remain unverified. Next 015 isolated discoverable challenge/authentication verified-result CAS after exact 014 CI; no deployment or real data.

### Exact migration014 closing evidence — 2027-01-01 02:21 UTC

81aa3f72d0c24b1bf3f537d9ae4836c17e61c385 exact clean local full sequence exit0. [Native/target/adapter run 53073777568](https://github.com/ambrecht/minimaltype-backend/actions/runs/53073777568) all success (native 164347158989, GHC9.10.3 target 164347158876, adapter 164347158611); inspected both native and target logs: three isolated DB modes actual onboarding-issued namespace isolation, same-owner dual/Alpha, actual credential/account change, expired/revoked/owner GUC rollback/reuse and retained ordinary/Alpha; exact role ACL and constant account-lock update rejection, 14 migration ledger/repeat and previous state preserved; 32-table exact canonical restoration, 52/0,400 properties,9 schema, strengthened TENANT-03 100/398/900+300 live donors. [Package 53073777561/164347158297](https://github.com/ambrecht/minimaltype-backend/actions/runs/53073777561/job/164347158297) actual packaged migration/repeat, authenticated readiness, anonymous refusal, restart/independent verified restore PASS; [artifact 18374633415](https://github.com/ambrecht/minimaltype-backend/actions/runs/53073777561/artifacts/18374633415) retained until 2027-01-08 02:18 UTC, not deployed. Remote 15/15 readback, main/alpha/restore refs unchanged. Historical NS-23 isolated SQL FAIL resolved at exact isolated scope; actual typed runtime/owner-lock dispatch remains mandatory before enabling. Next 015 isolated discoverable verified-result authentication, no runtime.

## GENESIS-PRODUCTION-0006 — 2027-01-01 (ID-01 isolated discoverable verified-result authentication)

Additive migration015 implements disabled anonymous challenge issue, scoped exact discoverable credential+handle metadata and trusted verified-result finalization. No HTTP, public enrollment, actual WebAuthn signature proof, membership, recovery or production auth. Owner derived from immutable credential; owner→ticket→credential locks; live owner/credential/purpose/binding/policy/handle/actual TTL, immutable BE, BS consistency and exact previous counter+BS CAS, 0/0 or increasing counters. Fresh hash-only token+production marker and ticket consumption atomic with counter/BS, post-lock/post-update/post-blocking-token-insert expiry checks and inner rollback. Anonymous challenge stays ownerless. Global active storage cap100 under distinct two-int advisory lock only issuance, bounded count; explicit READ COMMITTED requirement, other isolation fails closed. This is not a distributed/identity/source/attempt limiter or retained-history bound. [Internal contract](../../contracts/docs/production-discoverable-authentication.md).
- Base exact 81aa3f72d0c24b1bf3f537d9ae4836c17e61c385, final code/test patch SHA256 882c5a9db6b950586d006673f03a78acf08356447bf064fa7e2f7d2d82f6ff33, migration015 SHA256 09bd02443c7c601d0f466c49d7edd857803953b876b1f0d301a5df7db708692e. Independent security peer reviewed actual SQL/tests/locks and identified repeatable-read quota snapshot risk and exact five-minute fixture timestamp bug. First local run SQL and three actual lock race cases passed, failed synthetic quota fixture insertion (two different clock_timestamp values exceeded five-minute cap); corrected fixture to single statement_timestamp, actual quota issuer rejects non-RC and bounds count, no requirement weakened. Corrected complete local suite exit0.
- Final strengthened local run actual SQL and races passed: anonymous metadata and exact purpose/policy/handle/browser binding, wrong/stale/malformed/expired/revoked/disabled credentials and ticket, two unrelated owners/two credentials for one owner, zero/zero distinct ticket + BS transitions, ordinary token collision rollback, replay, actual account/credential disabled after positive lookup, existing namespace; quota100, actual RR fail-closed. Actual separate PostgreSQL connections: observed same anonymous ticket across two independent owners with 0/0 exactly one grant; distinct tickets same credential stale CAS only one; exact blocker transactionid unique token-hash wait crossing actual expiry and full counter/BS/token/marker/ticket rollback; actual committed account and credential disable during owner-lock wait with unexpired ticket and committed state confirmed, no partial grant; observed advisory waits and 99→100 exactly. No real device/authentication or capacity claim.
- Final strengthened full local sequence also exited 0: 15 migration checksum/ledger/repeat, canonical old Alpha/ordinary state unchanged, three-mode actual SQL, exact 32 restored tables/schema/roles, 52/0 Hspec,400 properties,9 schema, strengthened 100/398/900+300 ordinary tenant donors, hosted Alpha and standalone MVP lifecycle. Exact fresh remote CI and clean local repeat required. Production gate counts unchanged. Next separate action-bound step-up evidence only (016), before later add/remove/revoke-all consumption; no recovery activation, production deploy or irreversible real data operations.

### Exact migration015 closing evidence — 2027-01-01 02:43 UTC

f82b988354aa0438fd1dcdcffac826c2c8990d57 exact clean local full sequence exit0. [Native/target/adapter run 53076440896](https://github.com/ambrecht/minimaltype-backend/actions/runs/53076440896) all success (native 164355812137, GHC9.10.3 target 164355812522, adapter 164355812505). Inspected native/target logs actual five observed lock races (cross-owner same ticket, stale CAS, unique token expiry rollback, committed active-state change while waiting, quota99→100), actual RR reject and three isolated DB SQL scopes, 15 manifest/ledger/repeat and previous ordinary/Alpha canonical state preserved, 32 canonical tables restored, 52/0,400 properties,9 schemas, ordinary TENANT-03 100/398/900+300 donor checks and hosted Alpha/MVP. [Packaged run 53076440927/164355811696](https://github.com/ambrecht/minimaltype-backend/actions/runs/53076440927/job/164355811696) actual migration repeat/readiness/anonymous refusal/restart/verified independent restore PASS; [artifact 18376112388](https://github.com/ambrecht/minimaltype-backend/actions/runs/53076440927/artifacts/18376112388) retained through 2027-01-08 02:43 UTC, not deployed. Remote 15/15 readback exact; main/alpha/restore refs unchanged. SQL verified-result proof only; not production WebAuthn, distributed rate, or actual typed runtime. Next separately reviewable 016 stepup evidence, later lifecycle consumption.

## GENESIS-PRODUCTION-0007 — 2027-01-01 (ID-01 isolated action-bound step-up evidence)

Additive migration016 creates exact immutable intent and one-use evidence digest storage. Intent bound by composite FK to prior stepup ceremony purpose/owner/current production session/action/browser; remove target mandatory and same-owner; add/revoke-all target absent; historical unbound-shaped ticket denies. Evidence references exact immutable intent and same-owner verified credential, finite TTL=min(ticket,current bearer,observed+2min), no new auth session or lifetime extension. Exact trusted verified_uv=true flag (not actual signature proof), same-owner credential/handle, prior counter+BS CAS, immutable BE, live current production session/target after all blocking inserts, atomic CAS+grant+tickets and expiry rollback. Separate NOLOGIN stepup issuer has no auth-session mint/update/revoke or raw manuscript privileges, exact scoped helper EXECUTE and role/column grants. Owner active-intent cap4, READ COMMITTED only, no distributed rate proof. [Internal contract](../../contracts/docs/production-stepup-evidence.md).
- Base f82b988354aa0438fd1dcdcffac826c2c8990d57, final source/test patch SHA256 9fe385010e2f646013b662da91206fe4432a53b508fc347b0d05707061b50501, migration016 SHA256 7423e31be2336de81756d9836d60376fc1c385cd9b15f334dd153c7734aff294. First actual local run failed PostgreSQL ambiguous output-variable account_id in post-insert session check; corrected explicit alias, no weakened check. Corrected full sequence exit0. Independent actual SQL/ACL/lock review recommended target revalidation after blocking inserts and before-rollback no-state-mutation checks. Final strengthened candidate actual initial SQL passed: intent FK/target/action/owner/session/browser/purpose, no unbound authorization, UV/CAS/replay, grant collision rollback and retry, short deadline, same-owner independent proof credential, current session revoked after positive lookup, removal target revoked after actual lookup with explicit no mutation, exact unchanged bearer rows and no mint, immutable proof/intent and exact grant FK, scoped role/column ACL, live-bearer RR rejection/no partial ticket.
- Real isolated separate PostgreSQL connection races passed: same ticket/two credentials both 0/0 exactly one evidence, distinct tickets/same credential stale CAS one, real grant-hash uniqueness wait verified blocker PID/transactionid crossing effective session/ticket deadline and full counter/BS/evidence/consumption rollback, committed current bearer revoked while actually waiting on owner lock and fresh ticket denied with no proof mutation. No credential lifecycle action, no rate/load claim.
- Final strengthened full local sequence also exited 0: 16 manifest/ledger/repeat, canonical old Alpha/ordinary state preserved, three-mode actual SQL, 34 canonical restored tables/schema/roles, 52/0 Hspec,400 properties,9 schema, ordinary TENANT-03 100/398/900+300 live donors, hosted Alpha and standalone MVP. Exact clean source/CI required. Next 017 separate authority reduction remove/revoke-all under READ COMMITTED (stale RR can miscount last keys or miss newly minted sessions); exact consumed-ticket proof/intent/current session/browser/target binding, active proof credential, deny removal last active key, exact nondual prod-only token revocation incl current if target-backed, final deadline rollback after waits. Preserve ordinary/Alpha/foreign/dual markers and originals, do not re-auth after intentional revoke. 018 bound add registration separately. Recovery/public/runtime integration remain gated.

### Exact migration016 closing evidence — 2027-01-01 03:07 UTC

2072a608b3c25b8185c5abf07f8312d1b9eca1d2 exact clean local full sequence exit0. [Native/target/adapter run 53078949656](https://github.com/ambrecht/minimaltype-backend/actions/runs/53078949656) all success (native 164363837345, GHC9.10.3 target 164363837678, adapter 164363837693); inspected native/target logs actual four deterministic stepup observed lock races, three SQL modes exact FK/UV/CAS/target/current session/expiry/role and RR active-bearer denial/no partial state, no minted/changed bearer, 16 hashes/ledger/repeat and previous ordinary/Alpha canonical state preserved, 34 canonical restored tables,52/0,400 properties,9 schemas, ordinary TENANT-03 100/398/900+300 donor checks and hosted Alpha/MVP. [Packaged run 53078949743/164363837647](https://github.com/ambrecht/minimaltype-backend/actions/runs/53078949743/job/164363837647) actual packaged migration repeat/readiness/anonymous refusal/restart/verified independent restore PASS; [artifact 18376889743](https://github.com/ambrecht/minimaltype-backend/actions/runs/53078949743/artifacts/18376889743) retained through 2027-01-08 03:05 UTC and not deployed. Remote 18/18 readback exact; main/alpha/restore refs unchanged. Evidence only, not lifecycle/recovery or actual WebAuthn. Next 017 targeted removal/revoke-all, 018 distinct add-registration.

## GENESIS-PRODUCTION-0008 — 2027-01-01 (ID-01 isolated credential removal/revoke-all)

Additive migration017 fixed-action internal authority-reduction wrappers only. Dedicated NOLOGIN lifecycle revoker exact scoped metadata and credential/session revocation/proof consumption rights; no credential/account/session minting, evidence issuance/raw manuscript access or runtime membership. READ COMMITTED required; stale snapshot otherwise miscounts keys or misses new sessions. Current production bearer→owner lock→current token row→grant→proof credential/target locks and exact live rechecks, consumed original stepup ticket and immutable current bearer/action/target/browser/owner, policy1 2min bound; under owner lock deny last active key. Targeted soft revocation only exact same-owner credential, revoke all its unambiguous production sessions including current/expired if target-backed (unused target returns zero). Revoke-all revokes exact owner's nonrevoked production-only sessions including current, preserves credential, excludes dual marker. Ordinary/Alpha/foreign/dual and originals untouched. After writes verify expected intentional current revoke, final proof/current session deadline and atomic one-use consumption; expiry rollback all, no re-auth to undo deliberate revocation. [Internal contract](../../contracts/docs/production-authority-reduction.md).
- Base 2072a608b3c25b8185c5abf07f8312d1b9eca1d2, final source/test patch SHA256 9d7a5531f0fd7f4a24693e3e1d3bfed3c5625dedaf7c8fdf15ca8ca6d7694ba8, migration017 SHA256 07f22e387f8fb78b7040633e3de221ae3db176e6b170561770cf49db4d0cfcea. First full pinned local sequence exit0. Independent actual SQL/lock/ACL review found no execution blocker, recommended independent policy1 2min check and stronger RR pre-rollback unchanged fingerprint. Final strengthened actual core SQL and concurrency passed: exact consumed proof/target/current session/action/browser, expired and overlong policy proof, actual proof-credential/current bearer revocation after genuine proof, synthetic FK-shaped unconsumed source ticket denied; unused target zero, deliberate self+proof credential removal revokes exact active+expired associated sessions, last key denied, revoke-all exact count, original and protected namespace/foreign/dual fingerprints unchanged; exact roles/ACL.
- Real separate connection contention actual observed blocker/peer chains: last two independent valid own-target removals serialize under owner lock, exactly one active key remains, loser bearer and proof remain live/fresh and unconsumed, original unchanged. Both remove and revoke-all block on actual noncurrent token row beyond proof deadline with full credential/session/proof/original fingerprint rollback. Actual owner-first current revoke and separately labeled guarded privileged row-only admin revoke during wait deny fresh proof/no other state mutation; admin-only fixture tests defensive current row lock, not legal runtime revocation. Both RR actual valid proof calls deny and exact pre-rollback in-transaction fingerprints unchanged, genuine same proofs subsequently succeed RC.
- Final strengthened full local sequence also exited 0: 17 checksum/ledger/repeat, canonical old Alpha/ordinary state preserved, three-mode actual SQL, 34 canonical restored tables/schema/roles,52/0 Hspec,400 properties,9 schema, ordinary TENANT-03 100/398/900+300 live donors, hosted Alpha and standalone MVP. Exact clean source and remote CI required. Next 018 isolated add registration only, immutable one-proof→one-ticket association with exact source proof/intent/session/owner/browser and registration ticket, duplicate credential and expiry rollback, no new account/bearer; future retention must preserve mapping until source proof expires/consumed. Actual recovery, verifier/BFF/context/runtime and production acceptance remain gated.

### Exact migration017 closing evidence — 2027-01-01 03:35 UTC

a5f2c2518998b3dcf9b763e342417ffa10675ada exact clean local full sequence exit0. [Native/target/adapter run 53081565925](https://github.com/ambrecht/minimaltype-backend/actions/runs/53081565925) all success (native 164372276631, GHC9.10.3 target 164372276901, adapter 164372276880); inspected native/target logs actual five observed lock categories: concurrent last-two keys survivor/live losing bearer and proof, both remove/revoke-all noncurrent session-row deadline rollback, genuine owner-first and guarded privileged row-only current revoke waits, RR exact pre-rollback unchanged genuine proof RC retry. Three DB modes, 2min policy, exact action/target/current proof/ACL and original/legacy/dual/foreign preservation,17 hash/ledger/repeat and previous ordinary/Alpha canonical state,34 canonical restored tables,52/0,400 properties,9 schema, ordinary TENANT-03 100/398/900+300 donor checks and hosted Alpha/MVP. [Packaged run 53081565852/164372276097](https://github.com/ambrecht/minimaltype-backend/actions/runs/53081565852/job/164372276097) actual packaged runtime migration/repeat/readiness/anonymous refusal/restart/verified independent restore PASS; [artifact 18377464965](https://github.com/ambrecht/minimaltype-backend/actions/runs/53081565852/artifacts/18377464965) retained through 2027-01-08 03:32 UTC, not deployed. Remote 19/19 content readback exact; main/alpha/restore refs unchanged. Isolated authority reduction only; no physical recovery or production verifier/runtime accepted. Next 018 additional credential registration.

## GENESIS-PRODUCTION-0009 — 2027-01-01 (ID-01 isolated additional credential registration)

Additive migration018 binds one immutable registration ticket to one genuinely consumed-source, unconsumed add-credential stepup proof with exact owner/current bearer/browser/action and composite structural FKs (registration vs source distinct). UNIQUE(source_grant_hash), registration FK deferred NO ACTION prevents ticket-only purge while assignment exists; guarded synthetic complete session cascade removes ephemeral source/proof/registration/mapping not original. No runtime deletion. READ COMMITTED, explicit sequential owner lock then current token row lock, source grant→registration ticket→proof credential. Dedicated NOLOGIN add issuer no raw auth-session UPDATE/mint/revoke or raw credential UPDATE; private exact lock helpers owned existing lifecycle revoker and only executable by add definer. Registration ticket issue doesn't consume proof; TTL≤proof/session, causal issue no earlier than source consumed verification event. Verified-result UV=true, stable exact handle, globally unique canonical fresh credential ID/key/BE/BS/counter shape; duplicate no upsert/reassignment, same fresh ticket valid distinct-ID retry. Actual clock/current-session/proof-credential recheck after potentially blocking insert; atomic fresh credential+proof/ticket consumption, no new account/bearer/original mutation. [Internal contract](../../contracts/docs/production-add-credential.md).
- Base a5f2c2518998b3dcf9b763e342417ffa10675ada, final source/test patch SHA256 bbab2504ebd89469ce41123a77a19a9c5ad427d1a28474cb606c6caa721106c5, migration018 SHA256 f24ecfeb3730f4f30cd8b73acdd9040f1b0699e84e70ad71bb5c8a860e5e4a77. First full pinned local exit0. Independent actual SQL/lock/FK/ACL/test review recommended explicitly sequential lock calls (no SQL boolean evaluation order reliance) and causal verification-time lower bound. Final strengthened actual core SQL and contention tests passed: consumed-source proof/time/2min/owner/session/action/browser/handle/UV/key metadata, wrong namespace and revoked proof/current after ticket, duplicate same/foreign ID denied with valid same-ticket distinct-ID retry, two owners incl one adding second key, exact mapping/source FK and immutable target, registration-only purge refusal and synthetic complete-session ephemeral cascade preserving originals, predated otherwise structural registration refused without mutation, exact account/bearer/original fingerprint unchanged, exact scoped ACL.
- Actual separate PostgreSQL connection races passed: same proof two registration requests observed owner locks→one mapping/no orphan and winner usable; same ticket two new credentials actual lock chain→one fresh credential/proof/ticket; real global credential-ID uniqueness wait with exact blocker crosses proof deadline→complete rollback; actual current bearer or proof credential revoked while owner lock wait→fresh ticket denied and other state unchanged; RR issue/complete deny with in-transaction exact unchanged state and same live proof/ticket RC success.
- Final strengthened full local sequence also exited 0: 18 manifest/ledger/repeat, canonical old Alpha/ordinary preserved, three SQL modes, 35 exact restored tables/schema/roles,52/0 Hspec,400 properties,9 schema, ordinary TENANT-03 100/398/900+300 live donors, hosted Alpha and standalone MVP. Exact clean source/CI required. No account self-service/recovery, actual WebAuthn verification, public or runtime role binding. Next narrow typed Haskell namespace/context gate with exact prod marker, separate legacy ordinary/Alpha semantics and scoped test-only identity/app roles, no public route or retained package membership; then 100 production-provenance distinct owner pipeline (not concurrent capacity benchmark).

### Exact migration018 closing evidence — 2027-01-01 04:11 UTC

1e77b984c19be8b933a345287d5f9a8e090c2bc7 exact clean local full sequence exit0. [Native/target/adapter run 53084447920](https://github.com/ambrecht/minimaltype-backend/actions/runs/53084447920) all success (native 164381466663, GHC9.10.3 target 164381466328, adapter 164381466598); inspected logs five observed lock categories, actual causal predated ticket denial, one-proof/one-ticket immutable mapping/retention and guarded ephemeral cascade, exact scoped ACL, three SQL modes,18 manifest/ledger/repeat and previous ordinary/Alpha canonical state preserved,35 canonical restored tables,52/0,400 properties,9 schemas, ordinary TENANT-03 100/398/900+300 donor checks and hosted Alpha/MVP. [Packaged run 53084447932/164381466526](https://github.com/ambrecht/minimaltype-backend/actions/runs/53084447932/job/164381466526) actual checksum/repeat/readiness/anonymous refusal/restart/verified independent restore PASS; [artifact 18380307596](https://github.com/ambrecht/minimaltype-backend/actions/runs/53084447932/artifacts/18380307596) retained through 2027-01-08 04:09 UTC, not deployed. Remote 20/20 readback exact; main/alpha/restore refs unchanged. Isolated SQL additional registration only; actual independent verifier/runtime/recovery unaccepted. Next 019 typed Haskell namespace/owner transaction with narrowly scoped bearer and temporary isolated test memberships only.

## GENESIS-PRODUCTION-0010 — 2027-01-01 (019 isolated typed namespace and owner transactions)

Base 1e77b984c19be8b933a345287d5f9a8e090c2bc7. Source/test patch SHA256 8d8fc01df69172b6db4b1da5b902ffcf6c4e889133bc560b1d2f2c5201a55bfa, migration019 SHA256 4c0adcde4d956fbad716ecabb835b95737b51c081bafdf2cb25a70b47652edf3. Private namespace tag/constructor, exact exhaustive SQL revalidation no fallback, production targeted revoke only opaque production context; legacy ordinary lookup intentionally continues recognizing valid Alpha (historical contract), exact hosted Alpha additionally requires its live marker and singleton owner. Explicit READ COMMITTED authenticated owner transaction retains expected owner, transaction-local context, owner lock, token revalidation and entitlement. New narrow production bearer NOLOGIN group can only lookup/revoke production sessions, not verifier issuance. [Internal contract](../../contracts/docs/typed-account-context.md).
- Pinned local full sequence exit0: actual restricted distinct DB connections, production provenance issued through 013/015, legacy and dual-marker fixture, independent exact originals/receipts/changes/sequence, receipt retry, foreign read/write/expected-account denial, wrong connection SQLSTATE 42501 no fallback, injected receipt failure rollback and reusable connection, actual connection-default RR overridden by authorized RC, post-authentication revoked credential/account/Alpha marker invalidation, GUC reset, exact prod revoke. One comprehensive typed Hspec example 0 failures plus existing 52/0 and separate restore seed example, 400 properties, 9 schema tests, existing ordinary TENANT-03 100 owners/398 originals/900+300 probes. 19 migration ledger/repeat and previous ordinary/Alpha canonical state preserved; actual restored 35-table exact counts/fingerprints/schema/roles; hosted Alpha and standalone MVP passed. Temporary synthetic role cleanup PASS zero production group members; package assertion awaits actual fresh CI. Initial strict compilation caught test variable shadow and corrected compiler diagnostic match for negative constructor probe; no requirements relaxed. Independent security peer reviewed actual SQL/Haskell role graph and no static blocker.
- Exact remote clean run and four CI jobs pending. No production transport/endpoint/membership, actual WebAuthn, 100 production-provenance tenants, recovery, concurrency or real deployment acceptance. Next 100 distinct production-provenance owners through typed archive and sync (not 100 concurrent users), then real verifier and scoped transport.

### Exact migration019 closing evidence — 2027-01-01 04:42 UTC

ffc7cab3071f6f4c515f0dd40f82560a09a993a2 exact clean local full sequence exit0 on second repeat. First repeat passed native/SQL/typed/restore/hosted/schema and initial MVP scenarios but failed last MVP failure-cleanup scenario at fresh initdb due to **actual environment disk exhaustion** (FATAL No space left on device; 27 MiB available on workspace; 14 GiB accumulated synthetic test artifacts). Reclaimed only reproducible build directories of 158 marker-confirmed stopped synthetic lab instances, retaining all databases and archives; workspace free space 6.2 GiB. Re-ran entire unchanged exact suite exit0 (no test relaxation). [Native/target/adapter run 53087922322](https://github.com/ambrecht/minimaltype-backend/actions/runs/53087922322) all success (native164392529820, GHC9.10.3 target164392530016, adapter164392530057); independently inspected actual typed restricted-role 1 example/0 and zero production membership cleanup, 19 migration repeat, old state, 35 canonical restored tables/schema/roles, foundation52/0+400+9, ordinary100/398/900+300 and hosted Alpha. [Package 53087922318/164392529695](https://github.com/ambrecht/minimaltype-backend/actions/runs/53087922318/job/164392529695) actual packaged isolated release **no synthetic context roles or production memberships**, migration repeat/authenticated readiness/anonymous refusal/restart/verified independent restore PASS; [artifact18381692423](https://github.com/ambrecht/minimaltype-backend/actions/runs/53087922318/artifacts/18381692423) retained until 2027-01-08 04:41 UTC, not deployed. Remote 27/27 file readback identical, main/alpha/restore refs unchanged. Next 020 distinct-owner production-provenance typed archive/sync proof; actual public WebAuthn/BFF/recovery/host acceptance remains blocked.

## GENESIS-PRODUCTION-0011 — 2027-01-01 (020 test-only production-provenance tenant matrix)

Base ffc7cab3071f6f4c515f0dd40f82560a09a993a2, final source/test patch SHA256 d3e76b67b82b9a138f71405c3e4bce49b8a29a49b803860ac582074c21f4a2ce. No migration or runtime change. [Test-only contract](../../contracts/docs/production-tenant-isolation-lab.md). Extracted existing guarded Haskell test harness without changing prior assertions; separate new modular tenant spec. Actual disposable 100 distinct UUID owner/handle/credential + 200 independent 013/015 verified-result bearer markers, exact 4 temporary role edges, two bearer/two app connections. Each owner creates and independently replays/reads 3 exact Unicode/CRLF/NUL-bearing originals, shared IDs permitted independently and unique donor IDs scoped. 100 actual signed delta and 100 actual bounded snapshot continuations (one/first page, frozen highWater2); append third, verified exact second page and resume to seq3 before/after foreign substitution.
- First full native pinned local exit0, peer static test/SQL/role review no blocker. Final strengthened core actual typed suite PASS: 300 exact originals/receipts/changes with independent SQL persisted byte/digest/fingerprint/receipt JSON/change/kind/seq counts, eight retained non-020 synthetic row families exact fingerprint unchanged, 500 cross-scope +500 separate conflict/protocol probes, 100 live delta and 100 live snapshot donors before/after foreign request, 100 actual receipt failure rollback and cross-owner connection reuse, GUC reset, exact 4 temporary roles' membership edges no SET/ADMIN; 2 typed examples/0. Request fingerprint expected from same contract (not second canonicalization algorithm). Foundation52/0+400+9, ordinary100/398/900+300, 19 migration repeat, 35-table canonical backup/restore and hosted Alpha were retained. No actual WebAuthn, public or hosted identity, concurrent capacity, real devices, recovery or production acceptance.
- Final strengthened complete pinned local sequence also exited 0 (including standalone MVP lifecycle/concurrent initialization); exact fresh remote clean repeat and four CI jobs required. Peer reviewed actual extra persisted receipt SQL and sorted SHA fingerprints, no blocker. Next narrow internal typed identity-entry adapter after exact green; no public route or integration into previous active frontend branch.

### Exact 020 test-only closing evidence — 2027-01-01 05:10 UTC

f2ef501fbdadf9339eaf506afce98fdb5ed668bf exact clean local full exit0; [CI 53091091636](https://github.com/ambrecht/minimaltype-backend/actions/runs/53091091636) native164402567742, GHC9.10.3 target164402567555, adapter164402567778 all success. Inspected both native and target logs actual 100 independently provisioned owners/100 credentials/200 actual 013+015 hash-only provenances, 300 exact originals/receipts/changes and independent persisted receipt JSON/change semantics, unchanged eight legacy/non-020 synthetic row families, 500 scoped+500 conflict/protocol, 100 live delta and 100 live snapshot donors before/after, frozen third append exact resume, 100 actual rollback/reuse, typed2/0, zero members cleanup, 35 canonical restored tables, previous ordinary100/398/900+300,52/0+400+9. [Package 53091091654/164402567722](https://github.com/ambrecht/minimaltype-backend/actions/runs/53091091654/job/164402567722) actual no synthetic context roles or production memberships, migration repeat/readiness/anonymous refusal/restart/verified independent restore PASS; [artifact18382272785](https://github.com/ambrecht/minimaltype-backend/actions/runs/53091091654/artifacts/18382272785) retained until 2027-01-08 05:04 UTC, not deployed. Remote 13/13 changed files identical, main/alpha/restore unchanged. Test disk maintenance 28 stopped synthetic compiled-build dirs reclaimed only (all DBs retained), 3.8→4.9GiB free. No production global gate promotion. Next 021 narrow internal typed Haskell entry adapter plus additive migration020 scoped role; actual WebAuthn verifier/scoped transport separate.

## GENESIS-PRODUCTION-0012 — 2027-01-01 (021 isolated typed production entry adapter / migration020)

Base f2ef501fbdadf9339eaf506afce98fdb5ed668bf; final source/test patch SHA256 db478e65d7cb34c51111f2a30ca56446f77d009816b64baeffae5ac54130ca38; migration020 SHA256 55ff0cc842c9692c5a27915d53c996b2afd29557c4ebeefd7236548dfc703578. [Private internal adapter contract](../../contracts/docs/production-entry-adapter.md). Additive NOLOGIN genesis_prod_entry_api exact five 013/015 initial/discoverable function grants only, zero runtime membership/no raw columns, helpers/bearer/context/lifecycle/archives. New opaque validated canonical typed values, exact 32-byte CSPRNG server challenge with purpose-separated raw hash domain and independent browser binding domain, distinct existing 48-byte token text fingerprint grant/bearer; Haskell generates fresh raw bearer internally and passes only digest, explicit RC/RW owned idle connection, result returned only after commit, preserved verifier-time prior counter/BS CAS and explicit trusted UV shape (NOT cryptographic proof). Exact handle binding, ES256/RS256 identifiers and bounded COSE bytes, uint32, BS implies BE; no client owner selector/digest, no raw grant in logs or Show, no endpoint.
- Strict pinned compiler initial new test import/shadow warnings corrected without test relaxation; hidden raw constructors and grant Show compile negatives pass. First full pinned local sequence exit0. Independent security peer reviewed actual SQL/typed role, hash/parameter boundaries and rollback; strengthened independent test actor now sends only separately recomputed bearer digest to admin query (no raw bearer in SQL even test), exact wrong handle and nonzero counter no-increase, stale prior BS, actual committed synthetic credential revoke after positive metadata (unconsumed fresh challenge and bearer invalid), actual registration under connection-default RR with marker trigger requires RC; null-safe ACL. Final strengthened core actual typed4/0: distinct generated 6 bearer grants across 3 synthetic owners, genuine independently authenticated committed hash-only marker/old ordinary and Alpha deny, original exact read from separate grant, actual purpose/binding/handle/UV/BE/CAS/replay/global credential collision/wrong role denied, actual registration and login marker INSERT failure after token insertion with exact full credential/counter/BS/token/ticket rollback and same fresh retry. Migration020 role exact five non-lab function rights and zero members, no raw table/column/mutation/other permissions in upgrade/fresh/restored, exact temporary fifth test role removed before restore. Prior 020 typed tenant matrix 100/200/300+500+500+100 rollback, ordinary100/398/900+300, foundation52/0+400+9, 20 migration repeat previous state,35 restored tables and hosted Alpha retained. No actual WebAuthn, public runtime, production auth or deployment acceptance.
- Final strengthened complete pinned local suite exited 0 (including standalone MVP lifecycle/concurrent initialization); peer reviewed focused final privacy/CAS/RR/live-credential and role guard changes, no blocker. Exact clean remote repetition and four CI jobs required. Next isolated server-only WAI entry transport with exact scoped key ID/rotation, bounded admission/DTO and error shape; no public runtime or Alpha wiring. Independent real WebAuthn verifier then separate integration gate.

### Exact 021 (migration020) closing evidence — 2027-01-01 05:37 UTC

eedd55e95742a0ed81f7282ea70b0774d96bd0cc exact clean local full exit0; [CI 53094200275](https://github.com/ambrecht/minimaltype-backend/actions/runs/53094200275) native164412403514, GHC9.10.3 target164412403737, adapter164412403878 all success. Inspected both native and target logs actual typed4/0, server-generated canonical challenge/6 fresh committed hash-only grants, scope/purpose/UV/BE/CAS/replay/global collision denial, actual onboarding/auth marker failure rollback and separate narrow bearer reads, exact five-function no-raw capability in upgrade/fresh/restored, zero transient role memberships, 20 migration repeat previous state, 35 canonical restored tables, production100/200/300+500+500+100, ordinary100/398/900+300,52/0+400+9. [Package 53094200312/164412403562](https://github.com/ambrecht/minimaltype-backend/actions/runs/53094200312/job/164412403562) actual no synthetic context roles or production memberships, migration repeat/readiness/anonymous refusal/restart/verified independent restore PASS; [artifact18383991812](https://github.com/ambrecht/minimaltype-backend/actions/runs/53094200312/artifacts/18383991812) retained until 2027-01-08 05:33 UTC, never deployed. Remote 28/28 exact, main/alpha/restore unchanged. Local housekeeping 21 stopped synthetic compiled build directories reclaimed only (all DBs retained), 3.2→4.0GiB free. No production global gate promotion. Next 022 isolated internal WAI entry transport with exact scoped server key ID/rotation, strict closed DTO, bounded admission/body and generic sanitized response, no runtime binding. Independent actual signature verification and hosted/device acceptance remain open.

## GENESIS-PRODUCTION-0013 — 2027-01-01 (022 isolated internal WAI entry transport, no runtime)

Base eedd55e95742a0ed81f7282ea70b0774d96bd0cc; final source/test/contract patch SHA256 fe4431aa7f78bbe95cc76042e397b8dd354c5db0f31605bc8ccac061947de946. No migration or existing Alpha/ordinary runtime/entry role change. [Internal transport contract](../../contracts/docs/production-entry-transport.md) and [machine-readable closed DTO contract](../../contracts/internal-production-entry-v1.schema.json) exact SHA256 db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791. Separate internal WAI composition not bound by any app/dev executable. Actual IPv4 loopback + exact isolated Host, exact closed POST/raw path/query/method/content type/duplicate-safe bounded nested DTO, 256-bit lowercase hex server-only key ID and active/optional prior absolute expiry≤600s, distinct keys/no raw Show, constant-time secret match and no browser/forwarded/other-scope headers. Previous key rechecked after body and immediately before slot dispatch, active-only replacement ring explicitly removes prior (not hot rotation); no cancellation of already dispatched transaction. Shared cap2 fail-fast response admission, 16KiB body and 4s actual deadline, separate dedicated single-role slot, strict no-store/nosniff/no-referrer/sanitized requestId/error/retryability, raw bearer only successful trusted server response after commit. No public runtime/TLS or actual signature proof.
- First and initial strengthened full native sequences exit0 (actual five internal POST routes, separate actual committed bearer-digest verification, strict key/DTO, real marker fault 503 rollback, actual known/chunked oversized413 + incomplete body deadline and admission restoration). Independent peer reviewed actual source and cases. To avoid false-positive expiry-after-admission assertions, strengthened actual occupied two permits/third malformed active probe503 and reserved binding no mutation, valid-body duplicate/ambiguous framing, exact all other x-minimaltype header denials, DB marker role guard before independent digest/expiry lookup, fault ticket unused/attempt0 and two successful tickets consumed once.
- Two subsequent repeat attempts failed in test fixture only, preserved as FAIL evidence: first pre-expiry occupancy not observed in time; second new explicit body-read observation failed because fixture openBinaryTempFile handle remained open, preventing append by same Haskell process. Independent disposable Haskell probe reproduced isAlreadyInUseError=True before close, success after close. Corrected **test-only** handle closure and common MVar for serialized tiny observation labels/timestamps; strips synthetic observation header before production app and wraps existing request chunk reader to witness first actual read after auth+admission. No runtime authorization/admission change or relaxed assertion. Machine schema absolute-end regex parity and exact HTTP error status/reason mappings also hardened (previous schema validation was standalone only).
- Final corrected core actual PASS typed6 examples/0: both real partial body-read witnesses recorded before actual absolute expiry, third active malformed probe503, release active body and complete admitted previous body after actual expiry403; reserved binding no mutation. Active prior/new replacement/expired/unknown scope no-store/error, valid-body framing ambiguity/duplicates denied and reserved binding no mutation, exact five closed routes and nested root/prior/next duplicate/canonical/UV/CAS/replay negatives; independent narrow bearer role marker guard before actual hash-only lookup+exact UTC expiry, actual marker fault sanitized503 and its ticket unused, all positive consumption checked. Actual known/chunked oversized413, two incomplete body deadlines and cap2 admission/permit recovery; machine-readable actual positive request/response plus each app error validated against exact SHA, schema trailing-newline rejection and reason mapping. Previous typed4/0 and production-provenance100/200/300 etc, ordinary100/398/900+300, foundation52/0+400+9, 20 migration repeat and 35 restored canonical tables/role zero membership, hosted Alpha retained. No actual WebAuthn, public runtime, production deployment, hot rotation, operational clock/keys/TLS or distributed limit/capacity claim.
- Approved disk maintenance only older self-generated stopped disposable test state directories: 99 marker-confirmed owned non-symlink UUID dirs with completed synthetic start log, actual pg_ctl status=3 and postmaster absent; newest28 proven successful retained, all logs/evidence/remote commits and nonmatched paths preserved, never .mvp-lab. 4,988,980,197 logical bytes, free 2,932,436,992→7,944,495,104 bytes; exact IDs/bytes retained in private cleanup manifest. No user/production data deletion.
- Final corrected **complete** pinned local sequence exit0 including standalone MVP lifecycle/concurrent initialization, after recorded fixture failures; no requirements weakened. Exact remote clean run and four CI jobs required. Next 023 reusable dynamic loopback verifier harness startup/teardown + private mode0600 descriptor, synthetic preauthorized owners and independent service key, restricted child env and exact source/schema pins; then separate frontend branch/worker for actual independently cryptographic WebAuthn tests. No production transport binding.

### Exact 022 closing evidence — 2027-01-01 06:23 UTC

3e095c9faab079a9aa306df47d6575e2bcb55884 exact clean local full exit0; [CI 53098721137](https://github.com/ambrecht/minimaltype-backend/actions/runs/53098721137) native164426569297, GHC9.10.3 target164426569024, adapter164426569274 all success. Inspected both native and target logs actual real internal five-route/key/absolute prior-key expiry/body admission/committed digest/error/size/timeout recovery, exact hashed machine DTO db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791, 6 typed/0 and zero members cleanup, 35 canonical restored tables, previous production100/200/300+500+500+100, ordinary100/398/900+300,52/0+400+9,20 migration repeat previous state. [Package53098721145/164426568867](https://github.com/ambrecht/minimaltype-backend/actions/runs/53098721145/job/164426568867) actual no synthetic context roles or production memberships, migration repeat/readiness/anonymous refusal/restart/verified independent restore PASS; [artifact18386021398](https://github.com/ambrecht/minimaltype-backend/actions/runs/53098721145/artifacts/18386021398) until 2027-01-08 06:17 UTC, never deployed. Remote 20/20 changed files exact and main/alpha/restore refs unchanged. Next 023 reusable guarded dynamic loopback harness/descriptor/report, separate actual BFF verifier frontend worker after exact smoke. No production global gate promotion.

## GENESIS-PRODUCTION-0014 — 2027-01-01 (023 guarded reusable verifier harness, test only)

Base 3e095c9faab079a9aa306df47d6575e2bcb55884; final source/test/CI patch SHA256 4ef43f33ed2adb531de74d01c66671405613d3dbc806f50013a6721be9e83a6c; unchanged exact [internal DTO schema](../../contracts/internal-production-entry-v1.schema.json) SHA256 db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791. [Reusable harness startup, descriptor, exact driver report and teardown](../../contracts/docs/entry-verifier-lab-harness.md). No migration/application/runtime/deployment change. Exact clean commit/schema pin before and after explicit trusted local driver, dynamic fresh IPv4 PostgreSQL cluster using existing bounded collision listener/data-directory guard, actual SCRAM for synthetic admin/entry/bearer (no host trust, wrong admin password denied), actual test-only role/unique nonce/DB/role/loopback guard, pinned build before issuing 15min preauthorized fixture grants. Dedicated test-only dynamic WAI listener, separate two random synthetic owners/opaque handles/48-byte grants (digests only persisted), independent 256-bit service key, private mode0600 descriptor/report inside private mode0700 state. Driver env restricted (no ambient DB/service creds), explicit argv, 600s bound/private captured 2MiB output (no browser/profile file-size limit, never echoed/attached). Exact report kind/owner/digest/count validation (trusted driver assertion, NOT signature proof), independent SQL verifies two preprovisioned exact owner/handle/grant and one consumed onboarding per owner, one credential and ≥2 live markers each; exact expected digest→owner and separate restricted SCRAM bearer lookup, no extra session/ticket/legacy/Alpha/archives; role revoke/drop zero members and actual cluster/listener stop/private marked state removal.
- Earlier clean local candidate c016efd1d8bad1309189984a050a6eba77734c62 actual smoke exit0. Peer static review raised local TCP admin trust and expiry during cold build; hardened SCRAM admin + direct wrong-password negative, build before bounded grants, exact two/per-owner proof/report and nonblocking NOFOLLOW private read. Hardened separate clean local candidate b8fa8916f4bca49a7d19ecfa89e52e11196dd956 actual smoke PASS. Existing complete pinned native regression suite at hardened candidate exit0 (6 typed/0+52/0+400+9, exact 022 schema and 100 production tenants, ordinary100,20 repeat/35 restore/hosted Alpha/MVP).
- Final harness-only candidate actual clean local detached source 0594e664b7be3e8fb5ea2034178e74cf96cdc5cd: verified actual invalid marker, wrong nonce and wrong runtime SCRAM refuse before HTTP port, actual all five entry endpoints per two independent synthetic owners / four live committed grants, ten positive/nine negative smoke checks, independent exact per-owner/marker/token/consumption/role proof, actual role cleanup zero and state removed. Exact negative wrong source SHA/wrong schema SHA/untracked clean-source violation refuse before allocation; actual trusted child exit7 refused, harmless private output sentinel never leaked, no residual temp fixture, zero members cleanup despite child failure. Replaced blanket child file-size cap with bounded output pipe for virtual browser compatibility, rechecked source/schema after child. Peer reviewed actual final code/CI/cleanup and no static blockers. Local test worktree removed nonforce after clean; remote target is same final source tree with documentation, exact clean repeat + four CI jobs required. Smoke kind is transport-only inert result flags; independent actual signature/RP/origin/UV/BE/BS/counter and BFF same-origin/HttpOnly cookie/CSRF tests on separate fresh frontend branch next (virtual, not physical proof). No production auth/runtime/host/deployment, no real data.

### 023 final exact acceptance (isolated test harness only)

- Exact non-force source `309dd2a13f657fc3889606131cccfab7ecb8afef`, 15/15 files independent remote readback; protected main/alpha/restore refs unchanged. Exact clean local full command sequence (restore-port collision, pinned format/static, complete native random seed731711, schema9/0, standalone MVP, real clean harness smoke and guard runner) exit0. Cloud executor disconnected after completion; retained command result independently recovered exact PASS, workspace restored by fast-forward and pinned toolchain re-provisioned GHC9.6.6/PG17.12 exit0. No missing result inferred.
- Exact [CI native/target/adapter run 53102319928](https://github.com/ambrecht/minimaltype-backend/actions/runs/53102319928): native 164437834064, GHC9.10.3 target 164437834100 and adapter 164437833832 all success; actual native+target logs include 52/0 and typed6/0,20 migration manifest, SCRAM wrong admin/zero TCP trust, three startup negative probes, committed 2 owners/4 bearer transport smoke 10 positive/9 negative, independent stored/lookup evidence, zero prod members/state removed, wrong SHA/schema/dirty guards and private failed-child sentinel nonleak. Exact [package 53102319966](https://github.com/ambrecht/minimaltype-backend/actions/runs/53102319966) job164437833535 success; actual isolated runtime no production membership, authenticated readiness, restart, original-verified independent restore; [artifact18386388873](https://github.com/ambrecht/minimaltype-backend/actions/runs/53102319966/artifacts/18386388873) expires 2027-01-08 06:54:33 UTC, never deployed. Actual WebAuthn virtual/physical/hosted remains NOT TESTED by this harness smoke. Approved independent frontend worker uses exact detached harness source, not ongoing backend branch.

## GENESIS-PRODUCTION-0015 — 2027-01-01 (024 isolated role-bounded pool and readiness primitive)

Base 309dd2a13f657fc3889606131cccfab7ecb8afef. [ADR-002](ADR-002-ROLE-POOL-READINESS.md). Current Alpha one-role single slots are deliberately unchanged; its readiness checks compete for busy work slots (source-observed false-unhealthy risk), reviewed compose max_connections12 unchanged. New opaque disabled `RolePool`: fixed per-role STM tokens (capacity guard1..8 not production sizing, local test2 app/1 bearer + one separate reserved probe each), zero request queue, immediate explicit capacity/closed state; opening/closing count against local handle capacity; no automatic replay, uncertain disposal quarantines. Exact libpq idle, nonprivileged same database/session/current login and clean owner GUC + SQL4s/1s/5s checks before/after, dirty success fails/discards; clean idle DISCARD ALL + restored verified deadlines. Probe lane independent, in-flight explicitly unknown not outage; future runtime bounded freshness separate. Closed admission before draining, late worker closes rather than recache if supervisor cancelled. Connector owns pre-return cleanup, no hard total network/FFI shutdown SLA. No public/runtime/Alpha/host or schema changes.
- Strict initial format/compile errors fixed without suppressing checks. First candidate complete native/restore/format/static/schema/MVP exit0: typed10/0 incl four actual new restricted PostgreSQL cases; exact physical PIDs at isolated saturation 2+reserved, independent bearer scope, no work on rejected requests, real role/owner/GUC/transaction/timeout/rollback/reuse, PG lock/statement timeout, backend termination/reconnect/no replay, cancelled worker and closed-scope drain. Peer independently reviewed actual source and no static blocker; strengthened connector open failure/pre-return async cleanup and direct restricted SET ROLE/SESSION AUTHORIZATION negatives; explicit nonprivileged role flags verified every use. The hardened test initially failed strict unused-polymorphic bind; corrected actual type to MVar (), no test weakening; hardened full repeat exit0. All five new actual typed pool cases pass (11 total typed,0 failures), including direct restricted SET ROLE and SET SESSION AUTHORIZATION SQLSTATE42501, observed real connector-open PID cancellation before return and no callback, permit restored then exactly one successful callback, independent clean reset/no replay, role attribute check at each checkout. Complete pinned native/format/static/restore/ordinary/production100/52+400/schema9/hosted/MVP regression exit0; 20 migrations and 35 restored canonical tables. Final code/test build patch SHA256 16229cc5f23ad6de08324c8e824cf2f02419487274f169f00fe2cb19e5d3d48c, independent final peer static review no blocker. Exact clean remote full repeat and four CI required. No measured concurrent-user or production availability claim.

### 024 final exact acceptance (isolated role-pool primitive only)

- Exact non-force source `bfaa4b5f8608febde5c3289eefcc76b7163a0e31`, 13/13 remote file readback; protected main/alpha/restore refs unchanged. Exact clean local full native/restore/format/static/schema/MVP and exact verifier smoke+guard exit0. All five new actual RolePool Hspec cases passed, typed11/0 total, prior 52/0+400/schema9/100 ordinary and 100 production tenants,20 repeat/35 restored tables, no synthetic role membership retained. Exact [native/target/adapter run53105751473](https://github.com/ambrecht/minimaltype-backend/actions/runs/53105751473), jobs164448426670 / 164448426872 / 164448426823 all success. Actual both native and GHC9.10.3 target logs show all five pool cases11/0 and exact 023 harness smoke/negative guard retained. Exact [package53105751454](https://github.com/ambrecht/minimaltype-backend/actions/runs/53105751454) job164448426832 success; actual package no synthetic context roles or production members, authenticated readiness/anonymous denied/restart/original-verified independent restore; [artifact18387999262](https://github.com/ambrecht/minimaltype-backend/actions/runs/53105751454/artifacts/18387999262) expires 2027-01-08 07:24:38 UTC, never deployed. No actual throughput or runtime/host change.

## GENESIS-PRODUCTION-0016 — 2027-01-01 (025 disabled role budget and supervised monotonic readiness)

Base bfaa4b5f8608febde5c3289eefcc76b7163a0e31. [ADR-002](ADR-002-ROLE-POOL-READINESS.md) extended with actual pinned resource-pool compatibility review and explicit alternative. New `RoleComposition` fixed distinct Archive/Bearer/Entry lanes, overflow-safe total work+reserved+operations reserve budget before opening (test example4 work+3 probe+3 reserve≤12, not production sizing); no general caller probe checkout, single scoped linked monotonic supervisor, serial real probe sweep + minimum interval, record only actual completed result, no refresh on in-flight/closed, exact TTL age≥ cutoff, stale/missing→unknown, fresh failure dominates unknown, healthy iff all fresh. No snapshot DB/queue fanout, stopped marks unknown and joins before pool closure, no total FFI/network deadline guarantee. Existing Alpha/entry transport/contract and deployed host unchanged.
- Scope verified against GENESIS §12/§20, only development branch. Strict ordinary compile/parse/name-shadow failures fixed without warning/test relaxation; actual peer review no blocker. Current role probes test actual narrow function ACL visibility, not invoking end-user functions. Initial full pinned local exit0, four new actual cases (15 typed/0). Hardened UTF8 identifier bytes/NUL and zero prior connector failure guard, added actual deliberate negative completed probe (not DB outage) fresh-vs-missing precedence then ages ≥TTL unknown and recovery; final complete pinned native/format/static/restore/ordinary/production100/52+400/schema9/hosted/MVP exit0, five new actual cases16 typed/0,20 repeat/35 restored canonical tables. Additional strict compile-negative raw pool, role, composition, policy and monitor constructors unavailable PASS. Final code/test build patch SHA256 3124c2a2113f2972207c9a156f8020594d8ba97c5781ea3a1203b3b1691104fd. Independent final peer no static blocker. Exact clean remote full repeat and four CI required. No runtime, throughput/production or host acceptance.

### 025 final exact acceptance (disabled role budget/readiness only)

- Exact non-force source `4182e2d06303005d350928d26ffc3a91d41cd7ed`, 12/12 file readback; protected main/alpha/restore refs unchanged. Exact clean local full native/restore/format/static/schema/MVP and exact verifier smoke+guard exit0. All five new actual composition/readiness cases passed, typed16/0 total and compile-negative raw constructors unavailable. Prior complete regression retained (52/0+400/schema9/100 ordinary and 100 production tenants,20 repeat/35 restored). Exact [native/target/adapter run53108808461](https://github.com/ambrecht/minimaltype-backend/actions/runs/53108808461), jobs164457890405 / 164457890152 / 164457890466 all success; actual both native and GHC9.10.3 target logs show all five cases16/0 and exact 023 smoke/guard. Exact [package53108808416](https://github.com/ambrecht/minimaltype-backend/actions/runs/53108808416) job164457890098 success; zero packaged production memberships, actual authenticated readiness/anonymous denied/restart/original-verified independent restore; [artifact18389474211](https://github.com/ambrecht/minimaltype-backend/actions/runs/53108808416/artifacts/18389474211) expires 2027-01-08 07:57:15 UTC, never deployed. No actual runtime/throughput/SLO/host capacity proof.

### Independent frontend virtual cryptographic integration evidence (separate source pins)

- Exact [ambrecht/minimalType genesis/prod-webauthn-integration run53107686876](https://github.com/ambrecht/minimalType/actions/runs/53107686876), head `e2c587ff8e1f3754f66126009c1db1dcb1708a22`; isolated-production-entry job164454416333 and frontend-regression job164454416557 SUCCESS (independent remote branch/SHA/job/log readback). Actual official Chromium143.0.7499.4 (Playwright1200), pinned SimpleWebAuthn server14.2.1/browser14.2.0, exact detached backend harness `309dd2a13f657fc3889606131cccfab7ecb8afef` and internal DTO schema SHA db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791, fresh guarded SCRAM synthetic cluster and actual browser-virtual authenticator integration. Harness independently verified exact 2 distinct owners,5 committed live bearer digests,15 positive/29 negative checks, independent committed credential/marker/ticket and restricted bearer lookup, production group membership zero and private fixture/listener removed. This is actual cryptographic isolated frontend integration, not the earlier trusted-result transport smoke. Frontend regression logs actual 873 unit/110 files,48 cross-browser,209 release and89 A/B; no old frontend branch or deployed URL edited. Physical authenticators/device interoperability, recovery, wider algorithms, real host/TLS/ops and production wiring/acceptance NOT TESTED; no overall production authentication gate promoted.

## GENESIS-PRODUCTION-0017 — 2027-01-01 (026 disabled internal production archive WAI composition)

Base 4182e2d06303005d350928d26ffc3a91d41cd7ed. [Internal archive transport contract and test scope](../../contracts/docs/internal-production-archive-transport.md). New opaque rank-n ConnectionUse legacy slot adapter preserves public existing signatures and exact previous admission/error semantics; disabled production fixed BearerLane with authenticateProduction + release before ArchiveLane body/typed owner transaction, no fallback/replay. Existing archive domain/DTO/query/receipt/sync/export rules reused unchanged. Distinct canonical active-only internal archive key/ID+loopback Host, deny browser/proxy/other key scope/duplicate sensitive headers and framing; no entry/lifecycle routes or runtime. Ready key-only GET snapshot read/no DB/work admission, 200 all fresh else generic503/no role details. Bounded response admission2/body3.7MB/4s read/snapshot test14KiB, explicit no production authority config/rotation or capacity tuning.
- Strict compile warnings fixed and independent peer reviewed actual source no static blocker. First actual full candidate stopped at a test-contract mismatch after boundary and two-owner receipts/scoped read checks passed: recovery-page token is intentionally usable by the same entitled owner at retained export endpoint (shared manifest; independent capability), as exact SnapshotPostgreSQL and prior snapshot tests specify. Correct fixture asserts same-owner equality and foreign/delta-vs-snapshot denials, adds actual temporary synthetic cloud entitlement expiration/export token cannot confer sync/upload, restores exact deadline under owner lock. No domain/authorization weakening. Added independent actual simultaneous lease/PID witness. Hardened full candidate exit0 (18 typed/0); final added actual wrong-role connector valid donor common503/no fallback/no row, 100 repeated actual key-only stale-readiness requests no exact role PID set/probe callback change, compile-negative opaque lease/key/limit constructors. Ordinary strict name-shadow warning corrected without suppressing checks. Final complete pinned local format/static/native/restore/ordinary/production100/schema9/hosted/MVP exit0, 3 new actual Hspec cases19 typed/0, prior52/0+400,20 migration repeat/35 restored canonical tables. Final code/test build patch SHA256 d7d3418af8f360f71f8039b1ff63343e8a530a9389046eecb52fce9123511439. Independent final peer no static blocker. Actual test independent two 020 owners and genuine ordinary/Alpha/dual namespace donors, exact 201/200 receipt and independent reads, live signed donor and frozen window continuation, actual two partial body witnesses + overload/ready/timeout/retry/abort, typed independent revoke after pending-body witness and surviving second bearer, six expected exact persisted originals/receipts/changes and retained prior fingerprints, readiness snapshot no fanout/false outage/unknown recovery. All exact local candidate checks PASS, exact clean remote full repeat and four CI required. No runtime/host/public deployment; measured concurrent HTTP workload next only after exact test gates.

### 026 final exact acceptance (disabled internal archive WAI only)

- Exact non-force source `f0468d6af35cbb87906c3635888d88564dd08b7d`,19/19 remote file readback; protected main/alpha/restore refs unchanged. Exact clean local full native/restore/format/static/schema/MVP and exact verifier smoke+guard exit0. All three new actual internal HTTP cases passed, typed19/0 and compile-negative raw lease/key/limits; prior complete regression retained (52/0+400/schema9/100 ordinary and 100 production tenants,20 repeat/35 restored). Exact [native/target/adapter run53112691193](https://github.com/ambrecht/minimaltype-backend/actions/runs/53112691193), jobs164469944401 / 164469944079 / 164469944324 all success; actual both native and GHC9.10.3 target logs show exact two owner scope/201/200 originals/receipt/delta/snapshot/frozen resume/entitlement/overload/actual pending-body revoke/independent readiness/six persisted rows and retained fingerprints/wrong connector19/0 plus exact 023 smoke/guard. Exact [package53112691285](https://github.com/ambrecht/minimaltype-backend/actions/runs/53112691285) job164469944409 success; actual package zero production memberships and original-verified independent restore; [artifact18391186697](https://github.com/ambrecht/minimaltype-backend/actions/runs/53112691285/artifacts/18391186697) expires 2027-01-08 08:33:08 UTC, never deployed. No production service config, runtime route, host/key rotation or capacity proof.

## GENESIS-PRODUCTION-0018 — 2027-01-01 (027 actual fixed-budget isolated HTTP measured workload)

Base f0468d6af35cbb87906c3635888d88564dd08b7d. [ADR-003 measured methodology](ADR-003-ISOLATED-HTTP-WORKLOAD.md). Opt-in strict atomic admission aggregate only on disabled measured archive app, legacy unobserved admission semantics and existing budgets/route/DTO unchanged. Real staged primary preconnected simultaneous offered 1/4/10/25/50/100 authors per archive/read/sync, deterministic 1KiB/16KiB/256KiB varied UTF8 fixtures, actual client/WAI/admission observations, separate 503/success/other/transport latency/rate/bytes, explicit serial ≥0/≤3 recovery attempts per rejected logical operation separately, sampled server RSS/role PID/work/admit peaks/hardware/toolchain. 190 intended ramp writes +2 exact fault writes; 100 actual distinct-owner refusal and 200 live donors; independently retained prior state and exact new persisted original/receipt/change. Actual guarded owner-lock timeout and exact restricted blocked PID termination steps with concurrent other-owner/readiness plus explicit same-ID retry; separate fault timings. No arbitrary production performance threshold or cap tuning. Strict ordinary compile parse/name/import checks fixed. Initial actual workload executed all primary/recovery/donor/fault cases, independent per-owner persisted checks passed, but final global count193 vs192 because prior distinct 021 `ProductionEntrySpec` session240001 overlapped initial measurement range. Reject candidate evidence as final gate. Correct to explicitly disjoint 260000..269999 range with zero preflight and exact192 each of originals/state/receipt/change, independent initial state fields/fault absence, fullCompilerVersion. No count weakening. Initial measured 570 primary/24 success/546×503, admitted500/direct refused70, zero other/transport and546 explicit serial first-success recovery; 100 offered archive2/98 read2/98 sync3/97, actual client peaks69/62/57 (not 100 in-flight/admitted). Real 100 foreign404+200 live positive donors and actual blocked lock/termination503 with neighbor/readiness200 and explicit retry201/replay200. Hardened full actual pinned local run exit0, new measured case20 typed/0 and all prior52/0+400/schema9/ordinary & production100/20repeat/35 restored/hosted/MVP. Exact source/test patch SHA256 02cbb627f8aa3f6b588b4c2c8fb7cb3657eb4e3f9cc0eb0dbea02995ffb45f17; [actual measured baseline](PERFORMANCE_BASELINE.md) and [full aggregate metric JSON](evidence/workload-027-native-candidate.json). 570 primary offers/22 success/548×503, admitted540/direct refused30/518 post-admission 503 (subcause unmeasured), zero transport/other;548 explicit serial recovery first-success. At100 offered each archive/read/sync2 success/98×503 with actual client peak84/56/66 and admitted99/86/99; actual fault target503 1006.574 and27.745ms, concurrent neighbor/readiness200, exact explicit retry. Exact 192 each original/state/receipt/change, all prior retained synthetic fingerprints unchanged, zero extra rows/role backends. Independent peer no blocker. Exact clean remote full repeat and four CI required; no actual production capacity claim.

Exact remote 62cae76e748286a1db360494b4781c18a6298f41: full clean pinned local exit0 incl verifier smoke/guard; native CI 53116405438 job164481587220 and adapter164481586922 PASS, packaged53116405452 job164481587188 PASS; target-stack164481587131 **FAIL** at compile only (GHC9.10.3 -Wname-shadowing, observeWire local completed binder shadows later record selector). Correct only local binder names, no runtime logic/test weakening, rerun exact full gates before 028. Exact local 570 primary/24 success/546×503 (516 admitted,54 direct/492 post-admission),546 explicit first-success retries; native CI 570/18/552×503 (447 admitted,123 direct/429 post-admission),552 explicit first-success retries, zero other/transport; both actual independent192 each original/state/receipt/change and fault cases, no production throughput claim.

Exact corrected 027 `5fe7a2068e61c759b9628aa6fceed7d9f1fc27cd` full clean local exit0 + native/target/adapter run53117465397 jobs164484899474/164484899453/164484899173 PASS; packaged run53117465444 job164484899440 actual package no synthetic role/production membership, runtime/independent restore PASS and artifact18392583874 expires Jan8 09:20 UTC. Native and target both actual 20/0 and independent 192 each original/state/receipt/change. Exact local 570/24/546×503 (70 direct/476 post-admission), native570/20/550 (88 direct/462 post), target570/29/541 (112 direct/429 post), zero transport/other; every explicit serial recovery first-success. At100 target archive2/read4/sync4, actual client peaks93/62/67; fault503 1004.59/24.371ms with neighbor/readiness200. Correction only binder names, no runtime/test semantics. [Exact measured baseline and all per-phase files](PERFORMANCE_BASELINE.md). No production capacity claim.

## GENESIS-PRODUCTION-0019 — 2027-01-01 (028 isolated bounded FIFO and cause classification)

Base exact5fe7a206. [ADR-004 bounded bearer FIFO](ADR-004-BOUNDED-BEARER-FIFO.md). Default fail-fast and existing historical route/DTO/runtime untouched. Optional internally selected Bearer-only max1 FIFO, absolute monotonic queue admission deadline, masked ticket cancellation/atomic handoff/no steal/no replay/close cleanup, reserved probes independent, local handle/role/GUC/transaction hygiene preserved. Separate opt-in aggregate Used/Busy/Unavailable/Closed/Exception at exact adapter and queue counters; residual503 not fabricated. Actual three new FIFO tests plus five-outcome observer test and ordered repeated A/B read/account test, 25 typed/0+52/0+400/schema9/ordinary & prod100/20repeat/35 restored/hosted/MVP exit0. Two repetitions each account/read stages1/4/10/25/50/100, alternating A/B, same warmed data/pools/cap2 outer admission2 and fixed physical budget, explicit serial retry, no writes. 24 primary phases/760 offers each: fail-fast 33success727×503 =110 outer+617 Bearer Busy, no archive/other/residual; FIFO100ms 51success709×503=709 outer+0 Bearer Busy,21 queued/21 granted no queue expiry/full/cancel, no archive/other/residual. Zero unexpected/transport, all 727/709 explicit first-success retries. Thus moved rejection upstream plus small gain18/760, not throughput/SLO; at100 four phases fast3,3,2,1 and FIFO3,3,5,4 successes with tiny N. Exact ten table fingerprints unchanged including prior 027 data, both variants each100 foreign404+200 live positive donors, no role backends. Peer no immediate race blocker; ordinary held expiry tested, not exhaustive scheduler proof. Patch SHA256 c49ec62fa6a26796cdd444ff2a1c5d89c1af1635e1d825f056955e3042e214da includes separately checked negative compile probe, measured candidate aggregate JSON four files. Exact clean remote and all four CI required. Next sustained independently paced mixed save/read/sync, no-retry baseline vs bounded explicit jittered retries, driver missed starts, queue age and logical deadlines, readback/readiness; no production host/config/release.

Exact 028 `a7beb55fb62e9d66959d6cadf60c864b51ac5689` clean local full exit0 and all four CI PASS native/target/adapter53120263722 jobs164493687781/164493687470/164493687698, packaged53120263704 job164493687344 and artifact18394383101 expires Jan8 09:46 UTC. Both actual25/0, ten unchanged table hashes/zero role backends, packaged old runtime has no synthetic context roles/production memberships and independent original restore. Actual 760 primary each local fast31→52 FIFO, native24→44, target42→57; fast127/131/189 outer+602/605/529 Bearer Busy, FIFO all708/716/703 outer, queue grants22/20/23; zero residual/archive/transport/other, all explicit serial retries first-success. Direction repeatable but primarily moved refusal. [Full exact per-phase files and limits](ADR-004-BOUNDED-BEARER-FIFO.md).

## GENESIS-PRODUCTION-0020 — 2027-01-01 (029 sustained independently paced mixed HTTP)

Base exact a7beb55. [ADR-005 independent pacing](ADR-005-PACED-MIXED-WORKLOAD.md). Same fixed local cap/outer2, four arms no-retry/≤3-attempt explicit jitter × fail-fast/max1 FIFO100ms, 5/20/60 independently scheduled logical/s ×8s, 2720 planned with nonblocking driver16, drop late/center no-worker, actual scheduled-to-terminal vs response/deadline and no-send categories, queue-age aggregate and exact scope. Initial actual full exit0,26 typed/0+52/0+400/schema9/ordinary & prod100/20repeat/35 restored/hosted/MVP. All 2720 planned/launched,900 durable/900 independent exact HTTP readbacks, zero durable unacknowledged, driver drops, late acknowledgement, transport/other/extra rows/role backends and all sampled readiness Ready. At5/20 all arms40/40 and160/160. At60 for480 planned each: fail-fast no-retry465 within (15×503=12 outer+3 Bearer Busy), FIFO461 (19 outer;4/4 queued); fail-fast jitter first461→479 within,26 explicit extra attempts/27×503; FIFO jitter first462→480 within,18 extra attempts/18×503 outer,11/11 queue. Initial not final comparison: peer requested precise post-connect deadline/no-send and terminal decision timestamp separated from actual ack response. Hardened driver checks both before connect and before observed send, sent attempts vs connect/no-send separate and independent durable expected subset, queue age at same monotonic deadline decision; deterministic no-network tests pass. Actual hardened full rerun underway; no host, capacity/SLO/24h soak or retry policy acceptance.

Hardened full pinned local exit0: independent deadline-before-start/post-connect no-send deterministic self-test, separate terminal decision and response time, actual sent attempt counters, exact durable expected subset, queue-age same monotonic grant deadline observation; peer focused review no blocker. Source digest f5a778337464d63ba3874741d7c0ecdba4c30d122b95f3e5c10670c95d5e2c6f (sorted eight path-NUL-file bytes-NUL). 26 typed/0+52/0+400/schema9/ordinary/prod100/20repeat/35 restored/hosted/MVP. All 12 phases,2720 planned/launched/logical sends,2762 actual sent attempts,42 bounded extra retries, zero driver drops/late/no-send/transport/other/residual and all readiness samples Ready;912 send-attempted writes,899 exact durable/independent readbacks,zero unacknowledged,13 non-durable failed and no extra rows/role backends. At5/20 all arms40/40 and160/160. At60 fast no retry468 within (11 outer+1 bearer), FIFO462 (18 outer,1 grant8.05ms); fast jitter first458→478 within,28 extra attempts/30×503 (17 outer+13 bearer); FIFO jitter first467→480 within,14 extra/14×503 all outer,9 grants total41.84ms. Actual 60-phase duration ~8s and within-deadline rate58.493/57.734/59.535/59.995; per-op first/within N152–160 and separate actual quantiles in [ADR-005 and full aggregate files](ADR-005-PACED-MIXED-WORKLOAD.md). No host/cap/FIFO/production retry activation or SLO/soak. Exact clean repeat+four CI pending. Next root-prioritized P0 complete large independent byte-exact archive export, preserve safe >50k refusal in existing contract until bounded paged design actual gate; then observability and isolated encrypted-copy DR, actual separate host/key custody blocked.

Exact 029 `0d6f57f8f4b1434071b8ecb8ca49c91c0693dbd0` clean local full exit0 and all four CI PASS native/target/adapter53124263323 jobs164506271759/164506271405/164506271638; packaged53124263325 job164506271533 artifact18396200570 expires Jan8 10:22 UTC. Both actual native+target26/0,2720/2720 first/within deadline, no retries/503/drops/no-send/transport/late,912 durable/912 independent reads, no unacknowledged/extra/role backends and1008 readiness snapshots Ready each. Exact local2616 first/2658 within of2720,2781 sent attempts,886 durable/readback and transient60-rate fast none437/FIFO none467/fast jitter475/FIFO jitter479 of480; no drops/no-send/transport/late, readiness all Ready. Actual runner variation no hosted SLA/cap/FIFO/production retry activation. [Exact measured phase files](ADR-005-PACED-MIXED-WORKLOAD.md). Before exact repeat, removed only50 old stopped marked synthetic generated build subdirs after marker/ownership/pg_ctl/no-process guard,2.10GB freed (free3.09→5.20GB), retained all PG data/logs and newest28; no real user data.

## GENESIS-PRODUCTION-0021 — 2027-01-01 (030 disabled immutable ORIGINAL-EXIT v2)

Base exact0d6f57f. Existing s1 freezes mutable lifecycle state, capped50k/64MiB, old safe refusal retained. Separate disabled immutable original-only keyset export using existing unique(owner_id,archive_seq), frozen owner/epoch/highWater/total count/max seq, shared per-page authorized ExportOwnArchive even expired paid entitlements, opaque purpose-distinct oe2/oc2 HMAC and partial descriptor leaf+offset/rolling canonical SHA chain. Header≤101, selected raw≤256KiB/fragments≤100/actual encoded≤512KiB, bounded substring and strict large first incremental SHA/UTF8/UTF16, no large materialized manifest or transaction across pages, final count/max/clock/credential recheck. Structural internal schema, independent local serialized Python exact byte/HMAC verifier, 50,106 originals including6MB legal, frozen/fresh append and security/corruption negatives; no public route, migration or full account export. Initial static draft peer no blocker; first full command stopped before DB on test-local Hspec `pending` shadow, renamed to pendingClaims, added structural schema validation. Hardened full candidate running. [Private contract](../../contracts/docs/internal-original-exit-v2.md). EXIT-10 complete lifecycle metadata/refine/account export remains FAIL, no global gate promotion.

## RC integration pivot — runnable stage candidate (owner directive 2027-01-01)

The actual release path now takes priority over further isolated cases.
From exact green 029 baseline, the new non-Alpha executable
`minimaltype-production-candidate` assembles the reviewed entry and archive WAI
applications on separate real IPv4 loopback listeners and one role-scoped pool
composition. Explicit stage-enable, distinct service/cursor/password secrets,
fixed stage DB/marker/role graph, per-role permission probes and independent
readiness are required, no ambient libpq settings or fallback. New narrowly
scoped production logout uses production bearer authority only.
Actual clean local checkpoint 03eac055ddf980a33673f0d953d909fb825559a0:
the candidate compiled and ran on fresh SCRAM PostgreSQL with 20 exact
migrations; two preauthorized synthetic owners, 4 committed production grants,
29 positive/20 negative wire checks, including independent byte-exact archive
save/replay/read, sync/export, foreign denial and targeted logout.
Independent SQL checks tied every original to its receipt/change/state and
compared hash-only bearer markers and revocation. Scoped roles and private
cluster/descriptor removed after shutdown. This is native trusted-result
transport, not WebAuthn signature proof. Packaging worker independently ran
the stage migration adapter and fresh native restore, including strict role
graph and pending-ledger/wrong-role refusal; actual Docker package remains
pending exact CI. The earlier original-only exit v2 is preserved separately
on branch genesis/original-exit-wip-030, not needed to start candidate runtime.
No public/host deployment or production acceptance. The independently tested
virtual-WebAuthn frontend e2c587ff8e1f3754f66126009c1db1dcb1708a22 and its prior
entry-only harness are now being integrated by a separate frontend worker into
the actual candidate. Human/host/TLS/physical passkey, recovery, full account
export/lifecycle, operational recovery and release approval gates remain open.

## Actual private credential lifecycle integration (next RC)

Existing SQL 016–018 is now called by seven exact new private entry WAI routes
using the current production bearer, distinct scope key and same bounded role
pool. Migration 021 adds a separate seven-function NOLOGIN capability; only
the explicit isolated stage entry login gets it, not old entry/API/Alpha roles.
The actual native candidate local checkpoint f676e14c32760d0a2fbbb4f417af4748b6f9a497
compiled and exercised 21 exact migrations, 2 owners/5 production grants,
50 positive and 41 negative actual HTTP checks: add second key and use it to
log in, action-/target-bound UV verified-result step-up, replay/foreign
rejection, targeted prior-key session revocation, last-key refusal, revoke-all,
independent other-owner read. Independent committed credentials/proof grant/
ticket/consumption and original/receipt/change/state/bearer hashes matched;
all stage resources cleaned. Explicit trusted-result smoke (not cryptographic
WebAuthn). Source reviewed by independent security peer, no material blocker.
Frontend BFF actual lifecycle signature verification and physical recovery
remain required. Exact new package/CI pending; original runnable candidate
a067ca0 stays pinned for first real BFF vertical. No live deployment.

## Private original-only exit integration (same real candidate)

Owner re-prioritized working release; verified original-exit WIP corrected
full actual native exit0 (52/0,28/0,schemas9/9, native restore and MVP runtime).
Actual 50,106 frozen/50,107 fresh originals independently reassembled over
525 pages each with 7,842,779/7,842,805 exact raw bytes and extreme PG
microsecond date handling; no old s1 logic change. Exact algorithm is now used
by an actual private GET /api/v2/export/originals candidate endpoint, same
bounded admission and two distinct bearer/archive role leases.

Exact local 78e19b1fa964448d72cd75a0d79fb02ef3361748 PASS real native 21 migration
SCRAM runtime, two owners/five committed grants, 61 positive/44 negative HTTP
checks, including previous lifecycle checks and independent original-only
export pages: 300KiB valid Unicode across binary chunks, whole byte hash,
descriptor chain/count/max, freeze excludes subsequent append; fresh includes,
foreign live continuation rejected before and after positive donor, completion
not a page. SQL independently proved four stored originals/receipts/state/
changes and credential/proof/revoked-bearer evidence; cleanup complete.
No HMAC key exposed to BFF/driver. Native updated package 21 migration repeat/
pending/drift failure and independent restored original+role graph also PASS.
Remaining real BFF cryptographic lifecycle and download, full account data
export, recovery, monitoring/offsite restore, actual host/TLS/physical and
production acceptance. No public deployment.

## Actual runtime observability

Exact local c067709613fc6accc26ac58c3ef36016a2c15c89 native integrated candidate
61+/44− wire flow passed, followed by actual guarded disposable bearer-role
NOLOGIN and termination of only that DB/role's existing sessions. Authenticated
readiness 503 with fixed-schema redacted readiness_unavailable alert, restored
LOGIN then Ready/ready alert and independently unchanged committed evidence.
Periodic aggregate status class, 503, abort, WAI callback-latency bins,
admission and role pool health/occupancy; no raw request identifier, header,
key, cursor, text, SQL or public metrics endpoint. Scope is isolated stage,
not actual host/external notification or production monitoring acceptance.
Machine lifecycle DTO schema added separately, old entry schema pin unchanged.
Exact a067ca candidate stage Docker package verified CI53131006887, native
and adapter passed, Alpha package regression passed; target at time of this
note pending. Artifact18397919987 exact a067ca, expires 2027-01-08 11:26:52Z.
Actual multiuser recovery policy, controlled invitation provisioning, safe own
credential list, complete account export, user/host acceptance mapped in
RC-RELEASE-BLOCKERS.md; none is silently promoted.

## Own credential selector and explicit stage invitation

Exact local 437e856eef2e5f703b5d1142129eaade8aed31ee actual native integrated
67+/48− HTTP with 22 exact migrations passed: active own credential ID/time/
current flag before/after add, exact new bearer marker, no foreign selector,
removed/revoked current bearer denied, bounded read with no raw credential key,
handle, owner selector or guessed label. Existing add/remove/last-key/revoke-all,
archive+original-exit and actual redacted readiness fault/recovery retained.
Controlled explicit isolated-stage operator invitation tool actual native
22-migration package PASS: missing enable denied, private0600 one-use grant,
hash-only DB owner/handle/grant and explicit synthetic cloud day, same filename
refused/no duplicate mutation, independent fresh restore and exact original/
role graph. No actual user/account, self-service, recovery or hosted deployment.
New full native suite initial correctly stopped at prior migration-complete
assert before new021; fixed legitimate nonempty021/022 apply/repeat+retained
Alpha/ordinary fingerprint, full rerun pending. Stage exact package current
a067ca four jobs green, target still pending; no conflicting push.

## Stage encrypted-copy operational recovery evidence

Actual exact a067ca stage Docker CI53131006887/package artifact18397919987
completed success: runtime image/fresh SCRAM strict role graph, exact migration
repeat, loopback key-only readiness/entry denial/restart, no ports, independently
restored original. Native and adapter, Alpha package regression green; target
stack still running at this note. Artifact SHA256
90d02997d7dae243a45b6b75decc6e884580c587be569f24ea2934747b3ccaf5,
47,206,323 bytes, expiry 2027-01-08 11:26:52Z.

New actual isolated native encrypted-copy proof at local0344f7d: 22 migration
repeat + explicit stage invitation, private backup, standard authenticated
CMS AES-256-GCM synthetic independent recipient and public-only export,
copied ciphertext, wrong recipient/modified cipher refusal, all four decrypted
files byte-exact and fresh independent PostgreSQL original SHA/role graph
restore PASS. Deployable existing GPG export now has strict authenticated
decrypt/extract and actual package CI independent GPG encrypted-copy restore
script; local GPG agent Unix socket forbidden by sandbox, no GPG PASS claimed.
Real offsite storage/key custody and measured whole-host loss RPO/RTO still
blocked. Stage package CI will also test controlled invitation; no real user,
production data, host or public deployment.

## Exact runnable private stage backend CI complete
Exact a067ca0073583515bac57ca89b777a170d333c9d now all five backend jobs SUCCESS:
native/locked GHC9.10.3/adapter53131006856 jobs164527290920/164527290763/
164527290611, Alpha package regression53131006872 job164527290441 and actual
new private stage Docker package53131006887 job164527290585. Actual Next
integrated frontend first and diagnostic retry reach backend exact startup,
but Next HTTPS startup before browser still fails (TLS diagnostic), separate
frontend correction underway. No backend runtime/host/public acceptance
implied by backend gates. Next coherent stage source contains tested actual
lifecycle/credential selector, original-only paged exit, redacted ops and
synthetic independent encrypted copy/restore, full local regression pending.

## Coherent next stage local gates and actual initial browser vertical
Root independently verified official Chromium/real Next BFF/Haskell/PostgreSQL
integrated frontend exact 1aa46a0 job164534095141 against a067ca:
2 synthetic owners,5 committed grants,22+/10−, actual WRITE/save/Cloud/
independent exact read+receipt, logout/reload/relogin/local originals and
foreign denial,2 originals and3 revoked/2 live, cleanup zero roles. Actual
cryptographic browser integration, not physical devices or hosted activation.
The prior two frontend attempts failed before browser at actual Next TLS
startup; fixed frontend exact retry, no backend auth/TLS weakening.

Merged next candidate full local existing regression completed exit0 after
actual nonempty021/022 capability migration apply/repeat and retained
Alpha/ordinary fingerprint. Exact final stage local120c17ec20b5aa7da6db83393124f304de23aba6
native actual focused runtime 22 migrations,67+/48− same real archive/lifecycle/
original-exit/credential-selector/bearers, exact independent committed state
and actual redacted role-fault/503/recovery retained evidence, cleanup.
Actual 22-migration package invitation and separately keyed CMS encrypted
copy/decrypt/independent restore passed; GPG Docker-package gate next. No
global production acceptance. Separate full account export worktree is not
included in this coherent next stage push.

## Exact coherent private 91017 packaged encrypted restore
Exact 91017f7867bb4f340dd06a1901f4de3fbd7381ea actual Docker stage package
CI53133644058/job164535520427 SUCCESS, verified actual logs:22 migration
repeat, private synthetic one-use operator invitation and duplicate refusal,
independent GPG export/public-only recipient keyring and copied ciphertext,
wrong digest/key and tampering refused, four decrypted files byte-exact,
fresh PostgreSQL exact original hash/role separation restore, startup/restart/
readiness and no published API/DB ports. Artifact18399921904,47,358,352 bytes,
SHA256 37204e3b5c23e13ff5e8e0ab27d33712abc59ee6792820357aaa4341631309c7,
expires 2027-01-08 11:54:33Z. Exact native/adapter/Alpha regression green;
target at time of note in progress. Actual GPG synthetic independent restore
now passed, real offsite custody/independent host-loss/RPO/RTO remain blocked.

## Actual private complete owner archive artifact
Separate runtime implements owner-typed production GET /api/v2/export/account:
one RR READ ONLY bounded snapshot, explicit owner predicate + existing RLS,
static category field allowlists (originals, session_state, refine revisions/
links, account, entitlements, safe receipts/changes), exact binary fragments,
private0700/0600 artifact, single preparation/response permit,64MiB/1M/60s
bounds, SHA256 exact preceding NDJSON lines + category count/identity footer.
Separate fresh RC bearer/active owner/epoch/sequence check before any release,
cleanup through actual response callback, no Range/query/body/conditional.
Existing original-only paged v2 and old s1 semantics unchanged. No token/
credential/key/secret, derived projection or cache export. Tombstones/legacy
excluded explicitly pending owner retention policy, not legal data access
or complete accepted export claim. Larger legal accounts fail explicitly
rather than deliver a misleading truncated file; actual host quota review
and resumable policy remain.

Actual full existing native process after new code exit0:52/0 legacy,28/0
production, schemas9 and entire prior ordinary100/prod100/paced2720/restore/
MVP/hosted checks, original 50k paged exit retained. Independent complete
account fixture 50,107 exact originals incl6MB and50,107 states,100,264
records,44,724,267 preceding bytes hashed, expired entitlement; actual
blocked RR snapshot followed by independent typed append and guarded
synthetic metadata/refine/link commit: frozen2 originals/2 states/no revision
or link,11 records14,411 bytes; fresh3 originals/3 states/2 exact revision
bodies incl empty revision/1 link,18 records16,767 bytes; exact independent
original/revision SHA/UTF8/UTF16/category manifest. Actual mid-snapshot
production bearer revoke denied final artifact release; retained other
originals unchanged. Exact clean local d7d1b3428843c33828029271f6d7f351cdb6ed62
actual private HTTP 70+/56−, production grants5 across2 owners, machine
NDJSON schema and exact independent byte/category/manifest validation,
foreign/revoked/query/Range refusal and early client-close cleanup, all
previous lifecycle/list/original-exit and actual readiness fault/recovery.
Rebased onto exact91017 with diff only prior docs; source equivalent.

Independent security source review found no material private candidate
blocker. Actual frontend full account NDJSON streaming/independent download,
private optimized web stage/physical owner, retention policy, larger
resource acceptance and host release remain. WEB-STAGE-RUNBOOK.md precise
shared-namespace private TLS/approval checklist, ADR-007 recovery policy
proposal (second credential first, optional pre-enrolled high-entropy
one-use offline code; no public reset or real account). No live deployment.

## Exact coherent 91017 all five backend gates complete
Exact91017f7867bb4f340dd06a1901f4de3fbd7381ea completed SUCCESS on all five
backend CI jobs: native164535521031, target GHC9.10.3/PG17.12
164535520986, adapter164535520621 (run53133644108), actual packaged private
stage invitation/GPG encrypted-copy restore164535520427 (53133644058),
Alpha package regression164535520749 (53133644081). Existing exact 1aa46a
browser vertical against a067ca preserved; actual next lifecycle/original
exit UI and optimized whole-web stage CI separate. Actual complete owner
archive next candidate native full and exact HTTP/schema parity already
green, no unaccepted global gate promoted or host/public deployment.


### Full account export candidate native toolchain correction — 2027-01-01

Exact remote 034b8cb1798dfe0fa02b59c7d60fcdf752c3febf native job 164541227873,
run 53135478002 failed with 28 examples / one failure: the existing actual >50,105
original export PostgreSQL query invoked LLVM JIT and the extracted Debian test
toolchain could not load `libz3.so.4` (SQLSTATE 58P01). Native local baseline had
an ambient library. Exact stage package, Alpha compatibility and adapter passed;
target stack still pending at diagnosis. The signed already-pinned Debian
snapshot supplies libz3-4 4.13.3-1 amd64 SHA256
71383373523ef62d47eccf660cf6535c3febcbb3f88e54cb7a43124014b57359.
Add this transitive JIT runtime dependency to the existing lock and verify
all dynamic dependencies resolve, with libz3 loaded explicitly from the
extracted toolchain. Do not disable JIT, alter application/export behavior or
weaken the test. Fresh exact CI required; no release or host change.

## 023 actual private own-session overview and targeted revoke

Additive migration023 creates independent immutable non-auth random16-byte
session references and exact owner/target FK for recent-UV revoke-session
intent. Existing V1 routes/contracts preserved; V2 exact schema
604bc852303f1d914a690c53824648ac96d10349606c8a358220b827813e8dd9.
New GET sessions and POST revoke-session inside existing trusted entry scope:
owner from live production bearer only; no raw bearer/hash or guessed device
metadata. Exact own active session reference/credentialId/created/effective
expiry/current marker (cap100 failclosed), fresh action/target and current
session proof, owner-first lock and target row, one-use revoke exactly one
other production session, current/foreign/dual/expired denied; current logout
unchanged. No real data, public route, recovery authority or cleanup job.

Actual native candidate6a3ec4f2644d3230462226c37d910f75d4204ac1:
dual listener role-bound stage SQL and HTTP, 86+/70−, two independent owners,
six committed bearer grants (five revoked, one live), exact one other-session
target proof and preserved current/donor account, action/target/owner and
current target denials, positive donor before/after, independent DB exact
marker/proof/bearer hashes and original/receipt/change evidence, all existing
lifecycle and original/full account export routes + readiness outage/recovery,
strict private cleanup. Native first full run reproduced exact historical ACL
expected column mismatch (intent target_session_ref newly allowed only on
existing scoped lookup/stepup/lifecycle definer roles, not add issuer), then
corrected exact expectation; no permission/test weakening. Exact local
48c626fe0b164ab6c00a17d37025f7d3e7d87fbf second native full exit0:
52/0 and28/0, explicit stale proof (live donor unchanged), expired/current/
foreign/dual/ordinary/Alpha negative scope, raw target helper denied,
concurrency SQL and native restore/legacy/hosted tests, paced2720/906 exact
durable writes/no extra rows or role backends, 50,106 frozen +50,107 fresh
originals via525 pages exact hashes/UTF8/UTF16, full account artifact prep
5782ms/verify1534ms. Independent security focused review no material blocker.
Exact V2 structural schema + six old/new canonical request probes PASS.
Final combined clean source, target stack and actual browser session
management/whole-web stages remain to verify; no global release acceptance.
Bounded expired challenge/session cleanup, retention and distributed abuse
limits design only, documented alongside exact V2 contract. Recovery lost-all
keys policy still blocked pending owner decision ADR007.

## Previous exact full account corrected candidate and next session gate

Exact 59fd6f6c14da20904e8881002e3e3e03fc8482fc all five real CI jobs SUCCESS:
native164546516836, target GHC9.10.3/PG17.12 164546516733 and adapter
164546516544, run53137160753; Alpha package164546516710 run53137160762;
actual stage package164546516690 run53137160758. Prior034b native and target
same single SQLSTATE58P01 missing libz3.so.4; corrected exact locked dependency.
Actual native 52/0 and28/0 incl >50,105 originals, existing full account and
stage70+/56−. Artifact18400978869, ZIP47,423,893 bytes, SHA256
85314002f61c13f8da31521b3886e7ba58c927c1667f98f3e513c48938926ca1,
expires2027-01-08 12:25:57Z. Frontend1eabb actual integrated job164551009427
against exact91017 ordinary22+/10− and lifecycle24+/11−, second real
USB virtual authenticator, targeted credential removal, remaining key,
last-key401 and revoke-all200, two owner exact original-v2 downloads and
independent backend state verification/fault recovery/cleanup. No physical
or hosted acceptance, current optimized packaged web stage separate.

Final exact local b587cbf8e21161ce35f094e720505cc3d1e916bd actual private
session-management combined stage exit0 86+/70− including V2 wire schema,
two owners/six sessions, independent owner/target proof, revocations and
retained originals; exact full native separately48c626fe exit0. Publish
development branch only. Full exact new CI, actual browser own-session UI,
full account NDJSON browser, reviewed network/identity abuse controls,
retention/owner recovery/physical/host/offsite approval remain mandatory.
No global readiness status promoted.

## 024 actual bounded private entry abuse protection

Separate independent backend-only rate key, domain-separated HMAC digest
subjects (browser binding, presented credential, onboarding grant and owner
derived only from live production bearer). Fixed UTC minute global600,
binding24, credential48, owner100, grant24; singleton serialized RC budget
transaction commits before domain result; denied/replayed/failed verified
operations do not refund. No unbounded keyed cardinality, at most2400
opaque counter rows, expiry of those counters only, clock rollback cannot
reopen spent window. Generic429/no-store/retryable, no account/quota/raw
identifier details; ordinary/Alpha and archive remain independent. Old
success contracts pinned unchanged, additive rate error schema.
Independent security review no material source blocker; no public host,
no real IP/credential or token log, no production SLA.

Exact local8d5861da298f8c522eeddf104ebc009f26483518 actual private runtime
exit0:24 fresh migrations and dual listeners,187+/572−; reused binding and
same credential across rotated binding, actual authenticated owner rate
and shuffled unknown subjects exhaust aggregate budget. Sustained generic429,
independent DB exactly600 global charge, ≤2400 32-byte opaque keys, restricted
raw rights, exact two owners/six committed bearer/session markers and prior
credential/lifecycle/original/full-account/receipt/change evidence; archive
independently works while entry rate exhausted; actual readiness fault/
recovery and cleanup. Full native/target/package evidence pending.
No claim ingress source, BFF failed cryptographic assertion rate, distributed
abuse or physical/host readiness. Existing rate contract documents verified
direct peer boundary; no trust of arbitrary forwarding. Real rate thresholds,
owner recovery/retention and actual host/physical release still require
approval and evidence.

Exact local4cf561b804af690aa3ac86e9c6ac2f29004ef6f8 full native exit0:
52/0 and28/0, exact six function NOLOGIN entry role (old five plus charge),
anonymous entry owner-resolver refusal, guarded clock rollback cannot reopen
exhausted window, expired counter window resets bounded dedicated rows,
all SQL migration/restore/lifecycle/hosted tests, paced2720/904 durable writes,
100 foreign refusal/200 positive donor reads, zero extra rows or role backends
and preserved hashes, original >50k and full-account archive prep6419ms/
verify1600ms. Exact corrected stage contract remains independent; target
GHC9.10.3, packaged candidate and actual browser429, verified network
and BFF proof-failure controls still required.

## Exact own-session candidate and optimized whole-web package gates

Exactde78e04c0e44c497bce2a6dbdc85d80e98b13d81 all five CI SUCCESS:
native164553526141,target164553526622,adapter164553526474 (run53139414745),
Alpha164553526116 (53139414635), package-stage164553526031 (53139414582).
Artifact18401592955 ZIP47,433,861 bytes SHA256
5562db34aeb184468579b0a7a1fb6d4e671b59ac8fbfcc6163e8900954d30b8e.
Exact frontend55b9 whole-web run53140637272 actual exact91017 package
import via matching OCI image-store (no identity relaxation), optimized
Next/trusted HTTPS ingress and actual Chromium, two separately fresh
stages ordinary22+/14−, lifecycle24+/15−, extra ingress negatives,
independent actual PG and cleanup. Optimized frontend application
artifact18401812515 ZIP425,968,484 bytes SHA256
245d41b79ee577b005e8bdef76f56a9184ac3dd18a12f4ccb347ecb3a4fe1fc5.
No real hosted or physical acceptance. Next browser full account/session UI
against separately pinned accepted candidate; own-session virtual evidence
report uses exact same six-grant/five-revocation/proof/target checks with an
explicit distinct virtual label, no raw private secret. Rate local source
already verified; separate preverification/BFF/ingress work follows.

### Exact509e package startup correction (rate key ownership)

Exact509e52c8ef459b0cf1bcb50e6b83a19244668868 actual stage package job
164561248300/run53141858643: image build success, 24 migrations verified
twice, backend container exited1 before readiness. Static exact diagnosis:
new prod_rate.key was generated root-owned0400, missing from the final
UID10001:10001 runtime key chown. File-backed Compose secret does not remap
ownership, runtime nonroot cannot read it. Narrow correction includes rate
key in exact runtime ownership (0400 unchanged). Actual package guard now
checks source directory/admin secret root-only, all seven runtime source
files exact UID/GID10001 mode0400, actual mounted nonroot runtime can read
but not write those files and admin secret is absent. No secret values
read or logged. Local bash syntax and diff check PASS; local cloud no
Docker/privileged stage provisioner, actual package correction awaits CI.
Native/adapter exact509e SUCCESS at diagnosis, target pending. No new
runtime logic, no data change, no permission widening, no deployment.

## 025 independent private preverification cost budget and virtual witness

Additive migration025 preserves dispatch counter rows and separate capacity
(600 global, binding24, credential48, owner100, grant24), adds independently
locked preverify lane300 global, binding12/credential24 only. Shared private
fixed-lane helper inaccessible runtime, narrow existing entry-scope
POST /internal/v1/prod-entry/verify-budget canonical binding + presented
credential only, no bearer/owner/source selector. Backend-only rate key
and distinct HMAC domain, separately committed RC 204 or generic429.
No identity lookup, no cryptographic proof, no dispatch double count;
separate real cost budgets. Lane reset can't consume/reset other lane;
bounded2400+600 opaque rows, no raw identifiers. Exact machine request SHA
11e279935d70c19c9edab51dbb8aa6af682f4bd0fdfce15f81db8e917059352c.
Actual trusted BFF must invoke before cryptography/lookup on all four verify
routes, after exact Origin/CSRF/cookie/action/canonical ID. Invalid origin/
malformed/untrusted preflight and source limits remain ingress/BFF controls.
No public or hosted rate acceptance.

Exact local6a81ad50ec76a3bc85ceaa9b4ff81470ed96c25d actual stage25 migrations,
486 positive /580 negative HTTP checks; dispatch exhausted600 and newly
admitted independent preverify, binding12, credential24 across rotated
bindings, aggregate random canonical subjects exhaust300, no-store generic429,
invalid bearer/key/owner field denial, archive read remains available.
Independent actual database both exact global counts, ≤2400+600 opaque
rows, no direct app/bearer/helper/raw rights, two independent owners/six
committed sessions/target proof and preserved originals/receipts/changes,
actual readiness fault/recovery and cleanup. Independent security peer
no material blocker.

Exact localbee48c7906f244d844f574a2e290f97d7c533798 full native exit0 52/0 and
28/0, exact seven-function role, dispatch reset independent preverify,
migration repeat/nonempty/restore/Alpha/hosted, paced2720/902 exact durable
writes and no extra rows/role backends, 100 foreign/200 positive donors,
50,106 frozen +50,107 fresh >50k originals exact bytes/hash, full account
archive prep6165ms/verify1436ms. Root-approved explicit
production-candidate-session-preverify-virtual report retains six-grant/
five-revocation/proof/target checks, adds only observed minute and
domain-separated failed challenge digest. Independent DB proves exact unused
authenticate ticket attempt0 issued same minute and preverify counter ≥2;
no extra grant. Structural SQL generation and aggregate-only summary checked,
actual genuine BFF bad-signature then intended valid login not yet run.
No whole-run count across window rollover, no physical proof.
Preserve separate narrow c863 package owner correction; final combined
stage and remote full CI required. No competing push or live deployment.

### Request-only account closure candidate (not deletion)

Additive migration026, private stage status/request/cancel using existing
action-bound recent-UV evidence and exact production bearer. Current owner
lock, separate proof purpose, browser binding, explicit confirmation,
one latest durable request/cancel state; no change to accounts.state,
credentials/sessions, archive data or authority. See
[request-only contract and unresolved quarantine policy](../../contracts/docs/internal-production-closure-request-v3.md).
Exact local9caf58bde63e6107aef51f1ec901215dda0f8bbb actual stage exit0:
511 positive/600 negative, two owners/six committed sessions. Current
status none→pending→cancelled, explicit confirmation, duplicate fresh
proof and replay/cross-owner/action substitution/stale pre-cancel proof
denial, other live owner and own credential/session/independent reads
unchanged. Independent database exact one canceled request, request/cancel
each consumed, duplicate unconsumed, both accounts active, exact retained
originals/state/receipts/changes, no raw/foreign role capability, prior
dispatch/preverify quotas, actual bearer outage/ready recovery and clean
teardown. Peer independent no material blocker. Full pinned local
format/source/native/restore/schema/MVP exit0, 52/0 and all typed suites,
26 migrations repeated/nonempty/restore/Alpha, paced2720/893 exact durable
writes, no extra rows/role backends, 100 foreign/200 live donor reads,
50,106 frozen +50,107 fresh byte-exact >50k originals, full account
archive prep7504ms/verify1854ms with exact category/hash and fresh revoke
denial. New candidate remote CI and browser UX pending. No public activation.

Prior exact06b987464340532c00086f02dbc242fee3ab7cea all five fresh CI
success: native164571869416, target164571869284, adapter164571869003
(run53145241084), Alpha164571869438 (53145241236), stage164571868904
(53145241079), tested Docker artifact18404716975, 47,450,004 bytes,
SHA256 06daad86f192cc61e289c73d75e979045d68a47ef4a94a75e488522f52b866dd.
Exact backend pin preserved for separate frontend browser/package work.
No change to the launch gate or owner/host policy.

### Private derived search candidate (not public search/LIVE)

Migration027 restricted search role and scheduler, single owner-scoped
background work connection, existing derived projection/savepoint/retry
engine reused, actual bounded private candidate search and explicit
derived-only rebuild. See
[search v2 contract](../../contracts/docs/internal-production-search-v2.md).
Exact local71144094685e8d64fa4b743c52d3976de1549641 actual full stage
exit0 560 positive/575 negative, two owners/six committed sessions. Real
first projection failure/retry, seeded fourth prior attempts then actual
fifth failure visible, explicit own rebuild recovers, wrong owner/key/
query/foreign rebuild and original write denied. Exact own and foreign
search candidate IDs, keyset continuation, independent original readback,
NUL retained in original but replaced only in derived projection. All
derived chunks exact concatenation/bounds and all original/state/receipt/
change intact; direct restricted SCRAM unscoped/foreign zero and own
source visible, transaction-local context cleared. Actual worker stop zero
connections and durable queued job resumed on restart. Prior lifecycle,
closure, rate/preverify, export, reserved readiness fault/recovery and
teardown retained. Independent peer no material source blocker.
Actual native stage package adapter 27 migrations/four restricted SCRAM
logins repeat/drift/refusal and independent exact original/role restore
PASS; full format/source/native/restore/schema/MVP EXIT0, paced2720/890
durable exact independent readbacks, frozen50,106/fresh50,107 exact
originals and full account artifact prep6442ms/verify1507ms. No full public
search or production SLA; private BFF/UI/host and LIVE remain separate.

Exact prior8948c69366ff439973a3cc7bc10f96d573137751 all five CI green:
native164578551668, target164578551886, adapter164578551778
(run53147365648), stage164578551819 (53147365669), Alpha164578551604
(53147365668). Tested artifact18405147124, 47,459,292 bytes SHA256
711cf442cca3f32ddc02b870966c9383b99e2ee7668858eb49d6d8c3c96e7982.
Prior optimized whole-web frontend141c exact06b987 native ordinary22+/10−,
enriched30+/14−, packaged23+/15− and31+/19−, real Chromium/Nginx/Next/
Haskell/PG, actual nginx source-peer429 despite spoofed XFF/recovery,
both NDJSON downloads, selected other-session revoke and genuine failed
signature401/fresh valid login with independently checked minute and
unused ticket. Frontend full unit correction separately re-running; do not
conflate package test with final frontend source gate. No host changes.

Local workspace space reclaimed only older own stopped closure fixture
pgdata/build, exact marked directory identity, owner/no symlink,
PG_VERSION17, postmaster.opts exact path, no PID, pg_ctl status3, lock;
six fixture IDs 220f214c,3b11df40,8652fa3a,d0822777,ec7ca8a0,ffa6d7eb,
606,162,944 allocated bytes, free472,780,800→1,078,943,744 bytes.
Skipped unverified failed-cluster b2c7b2bd. Latest search fixtures,
markers, logs, remote evidence and all actual user/archive data retained.
Fresh exact remote CI required, no public activation.

### Private-test LIVE foundation (not actual live publication)

Additive migration028, strict default-off private stage mutation namespace
with explicit owner consent, confirmed independent segment, stop, exact
operation idempotency, hard bounded owner/broadcast storage, entitlement
and owner/current bearer. No reader/SSE/public visibility or archive replay.
See [contract and remaining public policy](../../contracts/docs/internal-production-private-live-v2.md).
Initial exact7644fa9 actual stage exit0 582 positive/538 negative,
2 independent owners/6 sessions and exact 3 private broadcasts/2 explicit
segment bytes/8 receipts, peer independently no material blocker. Final
exact0dfdb6869c9f85606224345f4216ce152178c9f5 actual full stage exit0
619 positive/627 negative, 11 retained broadcasts (A10+B1), 2 confirmed
segment bytes/24 exact receipts, 11th owner-A start denied. Explicit
consent and confirmed bytes, same operation/event/broadcast IDs valid
independently per owner, foreign/unknown/revoked/duplicate/mismatch and
post-stop/expiry denial; synthetic actual two-second broadcast expiry,
five-second paid expiry and stop remains allowed after paid expiry.
Exact original/receipt/change/state and prior worker/rebuild/restart,
closure/rate/preverify/account export retained. Separate actual default-off
stage29 positive/21 negative demonstrates even valid scoped key+bearer
cannot access private mutation route (404); actual Docker default-off
guard included, remote package pending. Native stage package adapter
28 migration repeat/pending/drift, four SCRAM restricted logins and
independent restored exact original/role checks PASS. Initial full local
regression after52/0 and identity/concurrency tests interrupted by cloud
transport reset (no full PASS). Exact same clean commit persisted;
pinned signed lab re-provisioned and full format/source/native/restore/
schema/MVP rerun exit0: paced2720/898 durable exact independent originals,
100 foreign/200 donors, frozen50,106/fresh50,107 exact original exit and
full account artifact prep6647ms/verify1487ms, Alpha ordinary preserved.
No production public LIVE, reader, SSE, visibility or policy.

Prior exact f45868448ee1fcd0942f6923408b6e43b44d80ea five CI green:
native164585347344, target164585347391, adapter164585347132
(run53149534840), Alpha164585347544 (53149534877),
stage164585346980 (53149534769), artifact18406875463, 47,508,002
bytes SHA256 219016c33ec102de4b060895bc3f02b1929904983654041328fabe9ad40b3608.
Verified prior optimized whole-web exact backend06b987/frontend141c package
artifact18405400361, actual browser/NGINX/Next/Haskell/PG, real virtual
auth/full account download/target session/rate proof; separate frontend
full correction verified 903 unit,48 cross-engine,209 release,89 A/B.
See exact frontend handover d27ca4888c9165293bd51655bd41e037bda730c0.
Latest closure/search/LIVE backend slices not a new whole-web acceptance.
Remaining real host, protected physical devices, recovery/retention policy,
offsite key custody/RPO/RTO, commercial billing, true LIVE, and authorized
24h soak/launch remain gated. No production or real data change.

### Final bounded mock billing entitlement/reconciliation slice

Additive migration029, separate disposable private Haskell loopback mock
webhook test only; no candidate/public listener, provider, pricing or
payment. Exact signed raw body+time, independently provisioned synthetic
opaque customer binding, current source deadline gate, monotone version
and exact event-id/payload receipts, atomic owner-locked grant/expiry/
revoke/reconcile. Mock authority cannot read originals, auth or directly
write entitlements; no real source overlap policy. See
[mock-only contract](../../contracts/docs/internal-mock-billing-v1.md).
Actual exact local implementation 25fe84abc9143c373e931b5283f4251008a656c1:
65+/38− private mock stage, two owners/four committed sessions, six signed
ledger entries (five applied/one older ignored), paid grant/expire/revoke/
restore, duplicate/mismatch/unknown customer/clock/raw signature/header
rejection, unchanged original and export rights. Independently verified
source-overlap refusal, synthetic entitlement preserved, exact role/process
cleanup. Previous full runtime stage 619+/627− also exit0. Native PG17.12
migrations29/four restricted stage SCRAM roles/repeat/drift/restore PASS.
Full format/source/native/restore/schema/MVP actual exit0: 52/0 and 28/0,
paced2720/904 durable exact independent originals, 100 foreign/200 donors,
frozen50,106/fresh50,107 originals/525 pages, account prep6382ms/verify1540ms,
9 schema tests and independent MVP restart/parallel cleanup PASS. Remote
CI on final commit pending. No new product expansion afterward.

Exact preceding efa40a7bacd74a4b96ca1da5546454fd62b08ea3 all five CI green:
native164595109048, target164595109422, adapter164595109398 (53152651860),
Alpha164595109132 (53152651859), stage164595109280 (53152651918), artifact
18407039349, 47,549,210 bytes SHA256
c349ee2bfdfea4529de1c31b1d21f38ad35d7491a62b5175fd0b904f0660cb0e.
Authorized bounded cleanup of only six older stopped marker-verified
synthetic fixtures (20a0e3a7,a324f011,df8291d3,e689b8c5,eb4b5bcb,ee6121e1;
pgdata/build only) freed 607,600,640 allocated bytes; free space
416,194,560→1,023,795,200. Unverified 9566e7d5 skipped; current latest
LIVE fixtures, logs and all real data untouched. See [final release dossier](RELEASE-DOSSIER.md).
