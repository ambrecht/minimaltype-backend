# Test matrix and reproducible evidence

## Fresh exact source baseline (2027-01-01)

Commit `951a32c4c4462b0498355f3a5f0ca43a584eacd6` (runtime tree derives from 33a8a665 + lab-only correction). Native, adapter, target-stack and package completed successfully on exact commit. PASS here refers to named baseline scope only.

| Scope | Status | Environment and command / evidence | Result |
| --- | --- | --- | --- |
| Manifest and shell/whitespace | PASS | cloud Linux x86_64, `(cd migrations && sha256sum -c manifest.sha256)`; individual bash -n on restore-lab-listener, test-restore-port-collision, verify-lab-restore scripts; `git diff --check f2720797..HEAD` | 11/11 checksum; scripts exit0; diff exit0 |
| Schemas | PASS | same cloud, `python3 contracts/contract-tests/test_schemas.py` | 9/9 actual |
| Native GHC9.6.6/PostgreSQL17.12 | PASS | [run 53063108481 job 164312608967](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108481/job/164312608967), disposable Debian 13 container; `scripts/provision-lab.sh && bash scripts/test-restore-port-collision.sh && scripts/check-haskell-format.sh && scripts/check-source.sh && scripts/run-native-lab.sh --randomize --seed 731711 && python3 contracts/contract-tests/test_schemas.py && python3 test/mvp-instance.py` | job completed success 00:37:24 UTC; log GHC9.6.6 PG17.12, 52 examples/0 fails, 400 properties, collision retry + original SHA exact, 9 schema; 27-table count/fingerprint/schema/ownership/policies/role restore; truncated backup denied; 9 actual operations 17 planned refused; hosted and isolated instance lifecycle pass. |
| Contract adapter | PASS | [same native run](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108481), Node24.24.0 `npm ci --ignore-scripts --no-audit --no-fund; npm run format:check; npm run typecheck; npm test` | adapter job and validation step success |
| Target stack | PASS | [same native run](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108481), `scripts/provision-stack.sh && scripts/run-native-lab.sh --target-stack` | [job 164312609047](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108481/job/164312609047) completed success 00:44:26 UTC; GHC9.10.3, 52/0 Hspec, 400 properties, exact 27-table restore and retained original export. |
| Packaged release | PASS | [53063108534](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108534), `bash deployment/alpha/assemble-release.sh; bash deployment/alpha/test-release.sh release` | [job 164312608646](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108534/job/164312608646) completed success; migration repeat, authenticated readiness, anonymous denial, restart, original-verified independent restore; [artifact 18369793689](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108534/artifacts/18369793689), 7-day retention; no live deployment |
| Local full native build | NOT TESTED | cloud lacks pinned GHC/PG/Docker | actual CI above supplies isolated native runtime evidence, no claim local runtime |
| Actual hosted/physical acceptance | BLOCKED | no legitimate connected server/device access, no private text/logs | no hosted request or active test executed |

Historical exact alpha/lab CI: [52806802749](https://github.com/ambrecht/minimaltype-backend/actions/runs/52806802749), [52806802942](https://github.com/ambrecht/minimaltype-backend/actions/runs/52806802942), [52904713095](https://github.com/ambrecht/minimaltype-backend/actions/runs/52904713095), all relevant jobs succeeded for their exact SHA.

| Risk | Existing executable test evidence | Additional production test required |
| --- | --- | --- |
| ID-01/TRUST-02/RATE-04/SESSION-05 | hosted-alpha-http.py one-use/expiry/CAS/legacy denial/owner recovery and restart; IdentityHttpLab/identity_http.py private synthetic login (not product fallback); security-definers.sql/login-security.sql/identity-maintenance-security.sql. Frontend Alpha BFF source and matching test driver, pin 33a8a665. | isolated production auth multi-account, real virtual WebAuthn, wrong RP/origin/UV/signature/replay/CSRF, credential/device lifecycle, expiry/revocation/rotation, rate/limits. Actual authorized devices separate. |
| TENANT-03 | Main.hs real roles, wrong account, same UUID across owners, owner-context reset, original UPDATE denied; SQL ACL; archive_http/sync_http/snapshot_http wrong owners and tokens. | 100 distinct synthetic accounts with overlapping IDs and cross-owner path/body/auth/token/receipt, concurrent revoke/write, pooled reuse and rollback; compare every original/hash and zero unauthorized results. |
| DATA-08 | Main.hs archive exact shared fixture incl NUL/CRLF/supplementary Unicode, 100 duplicate ops 10 connections, 100 distinct same-text, receipt injection rollback, huge projection isolation; archive_http independent exact read and lost-response retry. | extended representative original corpus, differing payload same identifiers, restart/kill/network/disk/resource faults, under bounds and oversized retention, hash comparisons. |
| SYNC-09/EXIT-10 | snapshot_http 104 originals pages/frozen metadata, backend restart, tampered/foreign/cross-purpose tokens, stale epoch, corrupt original fails; 50,105 refuses. sync_http high-water/retry/owner/expiry/missing sequence; adapter IDB probe. | complete three-profile multi-day offline/account-switch, lost ACK and browser reboot, cursor/version/resume, complete export beyond current limit without silent omission. |
| POOL-07/PERF-16 | reliability_http connection loss/reconnect, owner/statement timeout, terminated transaction no replay, admission/socket recovery; hosted limited 2 role slots/readiness. | measured bounded pool/admissions 1..100+ distinct concurrent users, busy/readiness distinction, shutdown/cancel/timeouts/no leak, 24h soak and measured workload. |
| DR-11/REL-14 | verify-lab-restore (27-table fingerprints, ACL and truncated dump negative), collision regression, packaged release scripts and manifest/role/migrate guard. | synthetic complete independent encrypted backup/decryption/host-recovery, measured RTO/RPO, roles/key rotation/re-enrollment, full rollback/restore and nonempty additive migration. |
| LIFE-12/BILL-17/SEARCH-18/LIVE-19/OBS-15/SEC-13 | scoped capabilities, export after expiry, projection job tests, health/readiness, transport/strict JSON/protocol tests. | full synthetic lifecycle/tombstones, mock signed idempotent billing, new bounded worker/search and independent consented LIVE ownership tests, privacy-safe alert drill, scans/SBOM/provenance and isolated ASVS/protocol matrix. |

Future results append commit + date + command + environment + actual outcome and reproducible run/artifact. Never weaken a test to get green. No live security/load/destructive operations. No actual user manuscript.

### TENANT-03 candidate (planned execution on next exact commit)

Existing native and target suites now call `run_tenant_matrix` in `test/identity_http.py` with the actual isolated private HTTP binary. Requires 100 distinct ordinary synthetic owners, 398 exact originals/receipts, 1,200 negative scope/conflict probes, role denials, transaction owner reset and actual receipt rollback. Positive per-owner original, receipt, delta, snapshot/export integrity and independent DB manifests/counters must match. This does not substitute for production hosted auth, pooled concurrency, search/lifecycle/live endpoints or 100 simultaneous-user capacity. Status NOT TESTED until exact CI log confirms.

### TENANT-03 first exact run — PASS at isolated ordinary tenant scope (2027-01-01)

Commit `89e5c6bc781c108b73842633042651e8819e6c23`; native/target/adapter run [53064945641](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945641), package [53064945590](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945590). Actual native log [164318609457](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945641/job/164318609457), target log [164318609420](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945641/job/164318609420): 100 distinct ordinary synthetic owners, 398 exact independently read originals and receipts; 900 cross-scope plus 300 protocol/conflict negative probes; two real 101-original snapshot donors, 100 distinct delta cursor donors, restricted role denials, transaction-local context reset on commit/rollback, real receipt-failure rollback and targeted logout. Both 52 Hspec/0 failures, 400 properties, 27-table restoration. Adapter and packaged candidate pass. [Package log 164318609053](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945590/job/164318609053) confirms actual packaged fresh migration/repeat, readiness, anonymous refusal, restart and original-verified independent restore; candidate archive [18371259613](https://github.com/ambrecht/minimaltype-backend/actions/runs/53064945590/artifacts/18371259613) retained 7 days, not deployed.

Same-owner donor freshness follow-up: before and after the complete rejection matrix, both real snapshot/export page tokens must remain valid and return the exact one tail original; after matrix all 100 delta continuations must return empty expected own window at original high-water. This rules out expiration as a false-negative explanation for rejection. Fresh follow-up CI pending, not PASS yet. Production tenantIdentity, pooled concurrency, all future endpoints, full product acceptance remain unproved.

### Strengthened TENANT-03 — independently verified 2027-01-01

Exact tested SHA `744b341616d2e01154d99db00eb1fe4e3d095a4c`: [native+target+adapter run 53066416232](https://github.com/ambrecht/minimaltype-backend/actions/runs/53066416232) and [package 53066416266](https://github.com/ambrecht/minimaltype-backend/actions/runs/53066416266), all jobs success. Native job 164323393367 and target job 164323393227 actual log: 100 distinct ordinary synthetic owners, 398 verified originals/receipts, 900 cross-scope + 300 protocol/conflict negative probes, 100 live delta cursors and two real live snapshot/export donors before/after rejections; restricted roles, GUC reset, rollback. Actual local signed pinned GHC9.6.6/PG17.12 full suite also exit0 on this exact SHA. Package log 164323393404 verified runtime repeat migration/readiness/anonymous denial/restart/independent restore, artifact 18372615697 (7d retention). No concurrent user load or hosted production enrollment. 52/0 + 400 properties + 27 tables +9 schema. Fixture elapsed 8.44s native CI, 8.60s target, 13.88s local, not ordinary API benchmark/capacity.

### ID-01 storage-only development candidate — local execution 2027-01-01

Base exact SHA `744b341616d2e01154d99db00eb1fe4e3d095a4c`, code/test patch SHA256 `a6441c4dc8abb357ca11465c43284b3df97efeb2f36723919174b7cdaa791e08`, migration012 SHA256 `4bd0e259bf95d08e7421a0cfe19a556e73d20cb6649f0330d82364a97faa8241`. Pinned native toolchain local Debian13/GHC9.6.6/PG17.12; actual executed `bash scripts/test-restore-port-collision.sh && bash scripts/check-haskell-format.sh && bash scripts/check-source.sh && bash scripts/run-native-lab.sh --randomize --seed 731711 && python3 contracts/contract-tests/test_schemas.py && python3 test/mvp-instance.py` exit0 after correcting two harness SQL delimiter errors. No test disabled. Exact result commit CI must be checked separately.

| Scope | Status (local candidate scope only) | Result |
| --- | --- | --- |
| Additive migration and nonempty upgrade | PASS | 12 file hashes and ledger; rerun already applied; old Alpha/ordinary active tokens, credentials and canonical originals/session hash fingerprint unchanged. |
| Structural production identity storage | PASS | Explicit inert synthetic marker test on upgraded, separate fresh and restored isolated databases; unique handle/global credential, two credentials per owner, FK bound provenance/ceremony, immutable key/owner/BE, finite TTL, uint32, BS⇒BE, one-way revoke/use, nonmember/ACL and fixed invoker trigger checks. Tests rolled back synthetic rows. |
| Actual backup/restore | PASS | 32-table exact canonical row fingerprint/schema/ACL/role restore incl new storage and role checks; malformed/truncated dump refused per suite. |
| Existing regression | PASS | 52/0 Hspec, 400 property cases,9 schema; TENANT-03 100/398/900+300 live donors; hosted singleton HTTP and separate MVP lifecycle pass. |
| Production WebAuthn/ceremony authority | NOT TESTED | no verifier or issuance function/routes wired. Prepare scoped definer transitions next; role-based synthetic admin storage constraints do not prove verified ceremony, expiry/replay consume or production auth. |
| Exact candidate CI | NOT TESTED | pending remote source commit and fresh native/target/adapter/packaged runs. |

### ID-01 storage-only exact source — PASS at isolated database foundation scope (2027-01-01)

Commit `e8a6d4c1348e4b5b46ee67c88be934b6c5db223b`: complete pinned native sequence independently exit0 on clean local checkout, native+target+adapter run [53068631977](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068631977) all jobs success (logs [native](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068631977/job/164330660516), [GHC9.10.3 target](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068631977/job/164330660229)); 12 hash/migration ledger/repeat, nonempty previous ordinary and Alpha hash preserved, three actual structural storage/role SQL runs (upgraded, fresh, restored); 32-table fingerprint/schema/role restore, 52/0 Hspec,400 properties,9 schema, strengthened TENANT-03 unchanged 100/398/900+300 incl live donors. Actual package [53068632033/164330660402](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068632033/job/164330660402) PASS, verified candidate [artifact 18371958933](https://github.com/ambrecht/minimaltype-backend/actions/runs/53068632033/artifacts/18371958933) retained 7 days and not deployed. Future ceremony/production identity proof remains open: no issuer, API membership, public endpoint, self-registration or production WebAuthn in this exact SHA.

### ID-01 preauthorized initial onboarding 013 — local isolated scope PASS, exact CI pending (2027-01-01)

Base `8a4fb1b9ba85ed337eab04ee6284cac7ab0ae629`, code/test patch SHA256 `b9b56a39d4d336beb74aff3bd8229285616509b3c708f43d465132f59048360d`, migration013 SHA256 `89f75aed60a9098a020f9be400b1212d3876edc72f4c99961ff2a4ecbb175b6a`, pinned Debian13 GHC9.6.6 PG17.12 disposable local. Executed full native sequence (collision regression, formatter/source, `scripts/run-native-lab.sh --randomize --seed 731711`, schemas, standalone instances) twice; first passed, independently strengthened exact PID/transaction-id wait and explicit namespace baseline; second exit0.
| Scope | Status (local candidate scope only) | Actual evidence |
| --- | --- | --- |
| 13 manifest/ledger/repeat + nonempty upgrade | PASS | Canonical old Alpha/ordinary active tokens/credentials/account/original/session state unchanged, migration 012+013 repeat ledger. |
| Scoped verified-result initial onboarding | PASS | Three environments (upgraded, separate fresh hosted synthetic DB, restored DB) actual SQL preauthorized grant/owner/handle/binding/purpose/expiry/policy, max4 outstanding, uniqueness, failed digest collision rollback, one-time consumption, fresh hash-only provenance. No real WebAuthn or self-service. |
| Scoped role boundary | PASS | exact minimal issuer column ACL, account lock-only update denied, private helper/old/API table/Alpha roles denied, no memberships; fixed definer search_path and PUBLIC denied. |
| Concurrent one-use & stale blocking wait | PASS | Separate PostgreSQL connections, same ticket exactly one credential/grant/consumption. Credential and session-token unique-index conflicts held by a real uncommitted competing transaction; waiter observed transactionid lock + exact blocker PID from pg_blocking_pids, actual DB expiry while waiting; rolled back blocker and verified no partial credential/session/provenance/consumption. |
| Namespace integration (NS-23) | FAIL at future production scope (known disabled baseline) | Generic ordinary SQL lookup still sees production-marked session, Alpha rejects, reproduced by synthetic test. No production runtime/public binding. Migration014 mandatory bidirectional isolation and scoped production lookup/context/revoke before any enablement. |
| Existing regression | PASS | Hspec 52/0,400 properties,9 schemas, strengthened TENANT-03 100/398/900+300 live donors; 32-table exact restore, existing hosted Alpha/MVP lifecycle. |
| Full exact candidate CI | NOT TESTED | Remote source commit and exact native/target/adapter/package runs pending. |

### ID-01 013 exact candidate PASS, isolated verified-result onboarding only

Exact commit 1f7512de396bb459bd1a28cfc7ace4828a9b7559: pinned local repeat exit0; [CI 53071721181](https://github.com/ambrecht/minimaltype-backend/actions/runs/53071721181) native 164340530485, target 164340531001, adapter 164340531140 all success, [package 53071721178/164340530578](https://github.com/ambrecht/minimaltype-backend/actions/runs/53071721178/job/164340530578) success. Real synthetic one-use, blocked-insert expiry rollback with verified blocker PID, three isolated DB SQL scopes, 13 migration ledger/repeat, 32 exact tables restored, 52/0 Hspec,400 properties,9 schemas, strengthened TENANT-03, actual packaged readiness/restart/restore. Artifact 18373533807 retained 7d. Production identity still NOT READY; NS-23 baseline FAIL; no live deployment.

### NS-23 additive 014 local SQL namespace candidate — PASS scoped, exact CI pending

Base 1f7512de396bb459bd1a28cfc7ace4828a9b7559; source/test patch SHA256 1ac006f310ebafc0a0781330d3f0f8d02f4b9948548ca60135f3604c188d7c6e, migration014 SHA256 45b937af5220bdde3a5705e790eb50d1e1731fa1acbb2bef2f6ed00a96e975ba. Pinned GHC9.6.6/PG17.12 disposable local. First full initial suite exit0; strengthened full sequence also exited 0 (three database modes, actual isolated MVP lifecycle) before exact clean-commit rerun.
| Scope | Status (isolated candidate) | Actual evidence |
| --- | --- | --- |
| 14 ledger/repeat and nonempty upgrade | PASS | Hashes unchanged, old generic and Alpha canonical state + active lookups retained. |
| SQL namespace lookup/context/revoke | PASS | Actual prod 013-issued token denied generic/Alpha; exact prod marker, owner/credential/account/deadline; same-owner dual/Alpha marker rejection; actual active credential/account state changes and rollback, GUC malformed/empty/wrong owner/reuse, targeted revoke/retry/rollback and retained genuine ordinary/Alpha. |
| Narrow role boundary | PASS | Actual app/auth/API/context role EXECUTE denials, exact column ACL, NOLOGIN/no membership, fixed definer search_path and PUBLIC denied, actual revoker constant account-update denied fresh/restored. |
| Existing isolated regression | PASS | 32-table exact canonical restoration, 52/0,400 property,9 schema, TENANT-03 100/398/900+300 donors, hosted Alpha. |
| Real production typed runtime/WebAuthn | NOT TESTED | No runtime member or endpoint; later gates require actual namespace dispatch/transaction locks, verifier/scoped BFF and complete multi-account acceptance. |
| Exact source CI and clean local repeat | NOT TESTED | Pending nonforce commit and exact native/target/adapter/package. |

### NS-23 014 exact isolated namespace PASS

Commit 81aa3f72d0c24b1bf3f537d9ae4836c17e61c385, full exact local exit0, [CI 53073777568](https://github.com/ambrecht/minimaltype-backend/actions/runs/53073777568) native 164347158989, target 164347158876, adapter 164347158611 all success; [package 53073777561/164347158297](https://github.com/ambrecht/minimaltype-backend/actions/runs/53073777561/job/164347158297) PASS, artifact18374633415 7-day retention. Actual three-mode namespace/role SQL positives/negatives and live state-change revalidation, exact old previous fingerprint, 14 ledger/repeat,32-table restore,52/0,400 properties,9 schema and ordinary tenant100/398/900+300 with live donors. Production runtime/BFF/physical auth NOT TESTED. Historical NS-23 SQL incompatibility fixed only at tested isolated scope.

### ID-01 015 isolated discoverable verified-result authentication candidate (local proof, exact remote CI pending)

Base 81aa3f72d0c24b1bf3f537d9ae4836c17e61c385; source/test patch SHA256 882c5a9db6b950586d006673f03a78acf08356447bf064fa7e2f7d2d82f6ff33; migration015 SHA256 09bd02443c7c601d0f466c49d7edd857803953b876b1f0d301a5df7db708692e. First synthetic quota seed failed exact 5-minute timestamp constraint, corrected to single statement_timestamp and explicit READ COMMITTED/bounded quota, no weakened tests. Corrected and final strengthened full sequences exit0 (15 ledger/repeat, old canonical state, 32 exact tables, three modes, 52/0,400 properties,9 schemas, ordinary TENANT-03, hosted Alpha/MVP).
| Scope | Status (isolated candidate) | Actual evidence |
| --- | --- | --- |
| Discoverable trusted verified-result SQL | PASS | Exact ticket, binding, credential and handle; BE/BS/counter CAS; two owners, two credentials one owner; zero/zero distinct; stale/replay/expiry/collision rollback, actual post-lookup credential/account state, production marker and legacy exclusion. |
| Storage admission/role boundary | PASS | 100 active cap, READ COMMITTED mandatory and real REPEATABLE READ reject, bounded count, exact role/column ACL, metadata limited to trusted identity group only, no runtime member. No public quota proof or historical retention cleanup. |
| Deterministic separate PostgreSQL contention | PASS | Observed actual blocker/peer chains: cross-owner same zero/zero ticket one grant, distinct same-credential stale CAS, actual unique-token expiry wait rollback, committed account/credential disable while owner-lock wait and nonexpired ticket, global cap99→100. |
| Actual WebAuthn/BFF/production runtime/credential management | NOT TESTED | No independent cryptographic verifier, real-device proof, production role membership or endpoint; upcoming step-up and lifecycle proof, scoped transport, typed context and 100 production owners. |
| Exact remote source CI | NOT TESTED | Pending commit, exact clean local repeat and native/target/adapter/package. |

### ID-01 015 exact isolated discoverable verified-result authentication PASS

Commit f82b988354aa0438fd1dcdcffac826c2c8990d57, full exact clean local exit0, [CI 53076440896](https://github.com/ambrecht/minimaltype-backend/actions/runs/53076440896) native 164355812137, target 164355812522, adapter 164355812505 all success, [package 53076440927/164355811696](https://github.com/ambrecht/minimaltype-backend/actions/runs/53076440927/job/164355811696) PASS; artifact18376112388 7-day retention. Actual three-mode SQL, five deterministic observed locks/races, READ COMMITTED quota and RR refusal, 15 migration repeat/nonempty old canonical state, 32 canonical restored tables,52/0+400+9, ordinary TENANT-03 100/398/900+300, hosted Alpha/MVP. No actual WebAuthn/BFF or runtime membership; production acceptance remains NOT_READY.

### ID-01 016 action-bound stepup verified-result evidence candidate — scoped local proof

Base f82b988354aa0438fd1dcdcffac826c2c8990d57; source/test patch SHA256 9fe385010e2f646013b662da91206fe4432a53b508fc347b0d05707061b50501; migration016 SHA256 7423e31be2336de81756d9836d60376fc1c385cd9b15f334dd153c7734aff294. First actual SQL completion failed ambiguous account_id reference; corrected explicit alias, complete corrected and final strengthened pinned local suites exit0 (16 ledger/repeat, old canonical state, 34 exact tables, three modes, 52/0,400 properties,9 schemas, ordinary TENANT-03 and hosted Alpha/MVP).
| Scope | Status (isolated candidate) | Actual evidence |
| --- | --- | --- |
| Exact intent/evidence and trusted UV result | PASS | Composite FK wrong purpose/owner/session/browser/action/target denial, unbound ticket refusal, exact credential/handle/UV/BE/BS/CAS, replay and collision rollback, short effective session deadline, independently revoked current/target after lookup denies with no partial state, immutable evidence, unchanged bearer rows. |
| Role and admission | PASS | Dedicated NOLOGIN stepup issuer has exact narrow rights and no auth-session mint/raw proof or manuscript authority; identity/context role separation; max4 owner active intent and actual RR rejection even with live bearer without partial ticket. |
| Actual lock races | PASS | Same ticket two 0/0 creds exactly one evidence; distinct same-credential stale CAS; actual unique grant hash wait crossing current session/ticket deadline with full rollback; actual current-session revocation during owner lock wait, fresh ticket and no partial state. |
| Credential lifecycle/recovery/real WebAuthn/runtime | NOT TESTED | Evidence only; no remove/add/revoke-all action, no public verifier/endpoint/members or physical acceptance; later 017/018 and typed runtime gates. |
| Exact remote source CI | NOT TESTED | Pending commit, exact clean local repeat and native/target/adapter/package. |

### ID-01 016 exact isolated action-bound stepup verified-result evidence PASS

Commit 2072a608b3c25b8185c5abf07f8312d1b9eca1d2, exact clean local full exit0; [CI 53078949656](https://github.com/ambrecht/minimaltype-backend/actions/runs/53078949656) native 164363837345, target 164363837678, adapter 164363837693 all success, [package 53078949743/164363837647](https://github.com/ambrecht/minimaltype-backend/actions/runs/53078949743/job/164363837647) PASS, artifact18376889743 7d. Actual four observed-lock races, three DB SQL modes, role/immutable FK/UV/CAS/current session/target and exact TTL/rollback, live RR reject, no changed bearer sessions, 16 ledger/repeat and old canonical state, 34 exact restored tables,52/0+400+9, ordinary TENANT-03 100/398/900+300, hosted Alpha/MVP. No credential lifecycle, independent actual verifier, runtime role or recovery acceptance.

### ID-01 017 isolated targeted removal/revoke-all candidate — local scoped proof

Base 2072a608b3c25b8185c5abf07f8312d1b9eca1d2; source/test patch SHA256 9d7a5531f0fd7f4a24693e3e1d3bfed3c5625dedaf7c8fdf15ca8ca6d7694ba8; migration017 SHA256 07f22e387f8fb78b7040633e3de221ae3db176e6b170561770cf49db4d0cfcea. First full native pinned local exit0. Final strengthened full native sequence also exit0 (17 ledger/repeat and previous state, 34 canonical restored tables, three modes, 52/0+400+9, ordinary TENANT-03, hosted Alpha/MVP).
| Scope | Status (isolated candidate) | Actual evidence |
| --- | --- | --- |
| Exact authority-reducing SQL | PASS | Real earlier verified-result proof; exact action/target/bearer/browser, expired/overlong, consumed original ticket mandatory, foreign/legacy/dual, revoked proof credential/current bearer rejected; unused target zero, deliberate self/proof key revoke, last key refused, exact active+expired token counts, originals and protected namespace/foreign fingerprint unchanged. |
| Scoped role boundary | PASS | Dedicated NOLOGIN lifecycle owner, two fixed-action wrapper EXECUTE, private shared helper denied API, no raw mutation/mint/evidence issuance/original authority for callers; exact column rights. |
| Actual observed concurrent locks | PASS | Last two keys/valid independent sessions → one active and live loser unchanged; remove and revoke-all each actual token-row wait crossing proof deadline → full fingerprint rollback; actual owner-first revoke plus guarded admin row-only revoke while waiting → fresh proof denied/no other mutation. |
| Transaction isolation | PASS | Both valid proof operations denied in REPEATABLE READ, exact unchanged in-transaction fingerprint, genuine same proofs succeed under READ COMMITTED. |
| Additional credential, recovery, actual WebAuthn/runtime | NOT TESTED | 018 one-ticket add registration next; no public endpoint or runtime membership; no verified physical recovery override or actual verifier production proof. |
| Exact source CI | NOT TESTED | Pending commit, exact clean local repeat and native/target/adapter/package. |

### ID-01 017 exact isolated targeted removal/revoke-all PASS

Commit a5f2c2518998b3dcf9b763e342417ffa10675ada exact clean local exit0, [CI 53081565925](https://github.com/ambrecht/minimaltype-backend/actions/runs/53081565925) native 164372276631, target 164372276901, adapter 164372276880 all success, [package 53081565852/164372276097](https://github.com/ambrecht/minimaltype-backend/actions/runs/53081565852/job/164372276097) PASS and artifact18377464965 retained 7d. Actual five deterministic observed locks and RR in-tx unchanged with genuine RC retry, three-mode SQL policy/current proof/target/last-key/exact scope+original protection,17 ledger/repeat and old state,34 canonical restored tables,52/0+400+9,ordinary TENANT-03 100/398/900+300; hosted Alpha/MVP. Not actual production auth/recovery/runtime acceptance.

### ID-01 018 isolated additional credential registration candidate — local scoped proof

Base a5f2c2518998b3dcf9b763e342417ffa10675ada; source/test patch SHA256 bbab2504ebd89469ce41123a77a19a9c5ad427d1a28474cb606c6caa721106c5; migration018 SHA256 f24ecfeb3730f4f30cd8b73acdd9040f1b0699e84e70ad71bb5c8a860e5e4a77. First full native pinned local exit0. Final strengthened full native sequence also exit0 (18 ledger/repeat previous state,35 exact restored tables,three modes,52/0+400+9,ordinary TENANT-03,hosted Alpha/MVP).
| Scope | Status (isolated candidate) | Actual evidence |
| --- | --- | --- |
| Exact one-proof/one-ticket and verified result | PASS | Source consumed proof/time/action/current bearer/browser/handle/key metadata/UV, overlong/expired/unverified/predated, duplicate same/foreign ID and valid retry, actual current/proof revoke, two owners and second key, atomic credential/ticket/proof, unchanged accounts/bearers/originals. |
| Structural FK retention and scopes | PASS | Exact composite source grant/intent and registration tuple, immutable mapping; registration-only purge blocked, guarded complete synthetic session cascade ephemeral only preserving originals; private lock helpers, exact NOLOGIN definer/column ACL, no raw session mint/revoke/UPDATE or manuscript access for add issuer. |
| Actual observed lock races | PASS | Same proof two registration tickets, one mapping/no orphan; same ticket two new IDs one credential/consume; actual held global credential-ID expiry rollback; committed current/proof revoke while owner-lock wait fresh ticket denies with other state unchanged. |
| Isolation | PASS | Both issue and completion RR live proof/ticket fail closed, exact state unchanged before rollback, same proof/ticket RC succeeds. |
| Production WebAuthn/BFF/typed context/recovery | NOT TESTED | No actual crypto/device/auth/public runtime. Next type-tagged Haskell exact revalidation/isolated roles, then actual verifier/key scopes and tenant acceptance. |
| Exact source CI | NOT TESTED | Pending commit, exact clean local repeat and native/target/adapter/package. |

### ID-01 018 exact isolated additional credential registration PASS

Commit 1e77b984c19be8b933a345287d5f9a8e090c2bc7, exact clean local full exit0; [CI 53084447920](https://github.com/ambrecht/minimaltype-backend/actions/runs/53084447920) native 164381466663, target 164381466328, adapter 164381466598 all success; [package 53084447932/164381466526](https://github.com/ambrecht/minimaltype-backend/actions/runs/53084447932/job/164381466526) PASS, artifact18380307596 7d. Actual five observed-lock race categories, three-mode causal/immutable mapping/FK retention/rollback and scope checks,18 ledger/repeat previous state,35 canonical restored tables,52/0+400+9,ordinary tenant100/398/900+300,hosted Alpha/MVP. No actual verifier/BFF/context/recovery production acceptance.

### NS-23 / ID-01 019 local candidate — typed namespace (scoped PASS only)

| Scope | Status | Actual evidence |
| --- | --- | --- |
| Exact namespace, opaque context, independent SQL ACL | PASS | Real restricted synthetic roles; ordinary/Alpha historical compatibility, prod exact lookup and revalidation, dual/foreign/expired/inactive denial, wrong connection 42501 no fallback, constructor/namespace inaccessible compile probes. |
| Authorized typed archive transaction | PASS | Actual production-issued contexts, exact originals/receipts/changes, replay, foreign expected owner/session, injected receipt fault rollback, GUC reset and reusable connection, default RR changed to explicit RC, credential/account/Alpha marker revocation after context creation, prod targeted revoke. |
| Transient roles and native regression | PASS | Cleanup verifies zero production group members, 19 migration repeat, old canonical state, 35 exact restored tables/schema/roles, 1 typed example + 52 foundation examples / 0 failures, 400 properties, 9 schemas, ordinary TENANT-03 and hosted Alpha/MVP. |
| Exact remote/packaged CI | NOT TESTED | Remote clean repetition and four exact CI jobs required; actual packaged zero production runtime members assertion added. |
| Production end-to-end | NOT TESTED | No runtime/public route; actual WebAuthn/BFF/recovery/100 production-provenance owners and concurrent capacity still open. |

### NS-23 / ID-01 019 exact isolated typed namespace PASS

Commit ffc7cab3071f6f4c515f0dd40f82560a09a993a2, exact clean repeat full exit0 after initial environmental ENOSPC in last MVP fixture (not suppressed; only stopped synthetic compiled build directories cleaned, all DBs retained); [CI 53087922322](https://github.com/ambrecht/minimaltype-backend/actions/runs/53087922322) native164392529820, target164392530016, adapter164392530057 all success; [package 53087922318/164392529695](https://github.com/ambrecht/minimaltype-backend/actions/runs/53087922318/job/164392529695) actual no synthetic context roles/production memberships and verified runtime restore PASS, artifact18381692423 7d. Actual typed restricted-role 1/0, exact namespace/context revalidation/no fallback, receipt rollback/GUC reuse and previous legacy compatibility, cleanup, 19 hashes/repeat,35 exact restored tables,52/0+400+9,ordinary100/398/900+300. Production-provenance 100-owner proof, actual WebAuthn/BFF, recovery and real production acceptance still NOT TESTED.

### TENANT-03 / 020 local isolated production-provenance typed matrix

Base ffc7cab3071f6f4c515f0dd40f82560a09a993a2, test-only patch SHA256 d3e76b67b82b9a138f71405c3e4bce49b8a29a49b803860ac582074c21f4a2ce.

| Scope | Status (isolated candidate) | Actual evidence |
| --- | --- | --- |
| 100 distinct production-provenance owners | PASS | Actual 013/015 restricted SQL issuance, 100 credential/200 distinct hash-only session markers, 2 bearer +2 app connections, exact four temporary role membership edges/no admin or SET. |
| Independent typed archive/replay/read and persistence | PASS | 300 byte-exact originals/receipts/changes, actual shared ID scope, independent bearer reads, persisted equivalent receipt JSON and change semantics, per-owner sync_seq3, eight non-020 synthetic row fingerprints unchanged. |
| Frozen delta/snapshot donor isolation | PASS | 100 actual distinct signed delta and snapshot continuations each, live donor before/after 100 ring substitutions, third append excluded from frozen highWater2 then exactly seq3 resumed. |
| Negative scoped operations | PASS | 500 cross-scope +500 separate conflict/protocol (including own operation conflict, purpose swaps and signature tamper), 100 injected receipt SQL rollback/reuse and GUC reset. No cross-scope success. |
| Full production gates | NOT TESTED | Test-only, sequential synthetic proof; no concurrency/load/physical authenticator, public API/BFF, live host or production acceptance. |
| Exact remote CI | NOT TESTED | Exact clean repeat and native/target/adapter/package required. |

### TENANT-03 / 020 exact production-provenance isolated matrix PASS

Commit f2ef501fbdadf9339eaf506afce98fdb5ed668bf, exact clean local exit0; [CI 53091091636](https://github.com/ambrecht/minimaltype-backend/actions/runs/53091091636) native164402567742, target164402567555, adapter164402567778 all success; [package 53091091654/164402567722](https://github.com/ambrecht/minimaltype-backend/actions/runs/53091091654/job/164402567722) actual zero production memberships, verified independent restore PASS, artifact18382272785 7d. Actual 100 distinct production-provenance owners,200 real-issued synthetic bearer markers,300 exact originals/receipts/changes,500 cross-scope+500 protocol/conflict,100 live delta and snapshot donors each before and after,100 actual rollback/reuse, eight unrelated synthetic row families unchanged, typed2/0+52/0+400+9, 19 migration repeat,35 restored tables, ordinary100/398/900+300,hosted Alpha/MVP. Not actual WebAuthn, 100 simultaneous-user capacity, complete product or production acceptance.

### ID-01 / TRUST-02 021 local candidate typed entry adapter (migration020)

Base f2ef501fbdadf9339eaf506afce98fdb5ed668bf; final source/test patch SHA256 db478e65d7cb34c51111f2a30ca56446f77d009816b64baeffae5ac54130ca38; migration SHA256 55ff0cc842c9692c5a27915d53c996b2afd29557c4ebeefd7236548dfc703578.

| Scope | Status (isolated candidate) | Actual evidence |
| --- | --- | --- |
| Canonical typed shape/cryptographic trust boundary | PASS | Bounded decode/re-encode, distinct purpose hash domains plus independent SQL stored digest check, UV flag and BE/BS/counter shape, CSPRNG challenge/opaque bearer, hidden raw constructors/grant Show compile probes. No actual independent signature proof. |
| Committed independent issuance, role | PASS | Actual 3 synthetic preauthorized owners, 6 distinct server-generated bearer grants, independent SQL hash-only committed markers, separate narrow typed bearer context and old namespaces reject; exact own archive through second grant, no caller bearer digest; dedicated narrow exact five-function role and no raw rights; actual temporary membership removed. |
| Exact trusted result scope | PASS | Malformed/noncanonical/purpose/handle/binding/UV/BE and prior CAS/BS, actual stale counter and nonzero no-increase, replay/global credential collision, committed guarded credential revoke after positive lookup denies still-live ticket, same ticket valid collision retry, explicit RC with RR default. |
| Transaction rollback | PASS | Actual injected marker fault after token insertion for onboarding and auth; exact credential/counter/BS/ticket/token state rollback, same fresh ticket succeeds after guarded fault removal. Existing SQL deterministic token collision tests still pass. |
| Regression | PASS | 20 migration ledger/repeat and previous state, exact role ACL three DB modes, 35 canonical restored tables, typed4/0+52/0+400+9, production-provenance100/200/300+500+500+100, ordinary100/398/900+300, hosted Alpha. |
| Full production gates | NOT TESTED | No HTTP/internal transport, actual WebAuthn/independent verifier keys, host/recovery/physical acceptance, concurrent capacity. Exact local clean repeat and four remote CI jobs required. |

### ID-01 / TRUST-02 021 exact typed entry adapter PASS (migration020)

Commit eedd55e95742a0ed81f7282ea70b0774d96bd0cc, exact clean local exit0, [CI53094200275](https://github.com/ambrecht/minimaltype-backend/actions/runs/53094200275) native164412403514,target164412403737,adapter164412403878 all success; [package53094200312/164412403562](https://github.com/ambrecht/minimaltype-backend/actions/runs/53094200312/job/164412403562) actual no synthetic context roles/production members and verified independent restore PASS, artifact18383991812 7d. Actual typed4/0, scoped role five exact functions and no raw rights all three DB modes, CSPRNG challenge/6 distinct bearer/commit hash-only independent proof, canonical scope/UV flags/prior CAS/BS, actual credential revoke after live metadata, marker fault rollback/retry both paths, previous production100/200/300+500+500+100,ordinary100/398/900+300,52/0+400+9,20 migration repeat,35 restored tables,hosted Alpha/MVP. No actual WebAuthn, public runtime, scoped transport, recovery or production acceptance.

### TRUST-02 / ID-01 022 local candidate isolated internal entry WAI transport

Base eedd55e95742a0ed81f7282ea70b0774d96bd0cc; final source/test/contract patch SHA256 fe4431aa7f78bbe95cc76042e397b8dd354c5db0f31605bc8ccac061947de946; machine-readable internal DTO SHA256 db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791.

| Scope | Status (isolated candidate) | Actual evidence |
| --- | --- | --- |
| Scoped service key authority and rotation | PASS | Real IPv4 loopback, exact host/key ID/secret, wrong/unknown/other-scope/previous removed/expired denied; both actual pre-expiry body-read witnesses, third malformed probe503, finish after expiry403, reserved binding zero. Two prior observation-fixture FAILs documented, final test-only handle closure and witness pass. |
| Strict bounded internal DTO and independent machine contract | PASS | All five actual POST paths, exact closed nested objects and duplicates at root/credential/prior/next, canonical size/UV/counter/flags, unknown owner/digest/token fields denied, no browser/forwarded/other scope, valid-body ambiguous/duplicate framing denied and reserved binding zero. Exact hashed schema positive actual request/response and error status reason parity, trailing-newline rejection. |
| Committed grant and error privacy | PASS | Independent actual narrow role marker guard first, digest-only SQL read exact owner/UTC expiry, separate grant and metadata, marker fault actual sanitized503 and exact no credential/token/grant/ticket consumption, no Set-Cookie/CORS, shared no-store/nosniff/no-referrer and requestId/error/retryability. |
| Resource bounds | PASS | 16KiB known/chunked body limit actual413, two incomplete real body deadlines503, third admission refused and capacity restored; no claim public SLA/rate/load. |
| Production end-to-end | NOT TESTED | Isolated internal composition, no runtime route, no actual WebAuthn/independent verifier/real server and key operational rotation/clock, TLS, physical or recovery acceptance. |
| Exact remote CI | NOT TESTED | Exact clean local repetition and native/target/adapter/package required. |

### TRUST-02 / ID-01 022 exact isolated internal transport PASS

Commit 3e095c9faab079a9aa306df47d6575e2bcb55884, exact clean local full exit0; [CI53098721137](https://github.com/ambrecht/minimaltype-backend/actions/runs/53098721137) native164426569297,target164426569024,adapter164426569274 all success; [package53098721145/164426568867](https://github.com/ambrecht/minimaltype-backend/actions/runs/53098721145/job/164426568867) actual no temp/prod members and verified independent restore PASS, artifact18386021398 7d. Actual real loopback five exact routes, observed prior-key expiry/body admission, no-store/errors, independent committed bearer/fault rollback, machine DTO SHA db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791,6 typed/0+52/0+400+9,20 repeat,35 restored tables, production100/200/300 etc, ordinary100,hosted Alpha/MVP. No actual WebAuthn or production key/runtime/TLS acceptance.

### TRUST-02 / ID-01 023 local candidate isolated dynamic verifier harness

Base 3e095c9faab079a9aa306df47d6575e2bcb55884, final source/test/CI patch SHA256 4ef43f33ed2adb531de74d01c66671405613d3dbc806f50013a6721be9e83a6c, unchanged schema SHA db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791.

| Scope | Status (isolated candidate) | Actual evidence |
| --- | --- | --- |
| Clean-source/schema and fresh fixture boundary | PASS | Separate exact local clean candidate, ordered manifest, dynamic actual loopback/data_directory, actual all-role SCRAM with wrong admin password refused/zero host trust; wrong marker/nonce/entry SCRAM refuses before listener; exact wrong SHA/schema/dirty source refusal before allocation. |
| Trusted explicit child, private descriptor/report | PASS | Two random preauthorized test owners/handles and independent random service key, server-only raw values in private descriptor file not stdout; child explicit restricted env/argv/bounded time+output; post-child source/schema pin. Actual all five internal routes twice, 10 positive/9 negative smoke cases, no browser/crypto claim. |
| Independent committed proof/cleanup | PASS | Actual 2 owners/4 committed live bearer markers, exact per-owner one credential/one consumed onboarding/2 live marker/session digest pairs, no extra state/legacy/archives, independent actual narrow bearer lookup. Role cleanup zero, actual listener/cluster shutdown and own marked fixture removal. Actual failed child rejected and sentinel private output not leaked, no residual fixture. |
| Regression / exact source CI | PARTIAL | Existing full pinned native candidate suite at hardened harness build exit0; final test-only harness changes separately verified exact clean detached candidate smoke+guard exit0. Final remote exact full local repeat and four CI required; target Stack harness runtime new gate. |
| Actual WebAuthn / production | NOT TESTED | Child report kind not signature proof, transport smoke inert flags only. Independent fresh frontend virtual authenticator verification, actual physical devices/host/TLS/ops/recovery still gated. |

### 023 exact final CI (isolated)

| Evidence | Status | Scope |
|---|---|---|
| Exact clean local + native and target Stack | PASS | 309dd2a all actual complete regression incl 52/0+typed6/0+schema9, standalone MVP, actual exact 2-owner/4-bearer smoke 10+/9−, all guards and cleanup. CI run53102319928, jobs164437834064 / 164437834100 / 164437833832. |
| Exact packaged candidate | PASS | 53102319966/164437833535, no production memberships and original-verified independent restore; not deployed. |
| Independent actual WebAuthn/host/physical | NOT TESTED | Harness report label is not signature proof; separate frontend branch and actual verifier/device/host acceptance. |

### 024 role pool isolated primitive (candidate)

| Evidence | Status | Scope |
|---|---|---|
| Two-role fixed local capacity + reserved app probe | PASS | Initial complete local candidate actual PostgreSQL PID evidence at work2+probe1, third Busy callback not executed, separate bearer no manuscript rights, concurrent probe in-flight not outage. |
| Clean owner/role/transaction/deadline, fault/discard/reconnect | PASS | Initial candidate actual typed two-owner scope, domain rollback/GUC clear; dirty GUC/open transaction/timeout policy/wrong connector denied; actual statement/lock deadline, cached backend kill, probe failure/reconnect, callback cancellation, closed admission/late close. |
| Connector pre-return failure/cancel + restricted role-switch + privilege flags | PASS | Hardened complete candidate exit0, real connector PID before cancellation, no action and permit recovered, direct actual role-switch denials 42501, exact role attributes on every lease. Five added actual cases, 11/0 total typed. No close-failure injection/remote network partition proof; code quarantine reviewed. |
| Exact clean remote CI/regression | PARTIAL | Hardened full local candidate exit0 (52/0+400+typed11/0+schema9, prior 100 distinct production tenants,20 migrations,35 restored tables, hosted/MVP); exact full repeat and four CI still required. |
| Throughput, runtime readiness and production | NOT TESTED | No runtime hook or changed Alpha; no measured workload/SLA/concurrent-user/host acceptance. |

### 024 exact final CI (isolated)

| Evidence | Status | Scope |
|---|---|---|
| Exact clean local + native and target Stack | PASS | bfaa4b5 full actual role-pool5 cases, typed11/0, prior complete regression and exact 023 harness; run53105751473 jobs164448426670 / 164448426872 / 164448426823. |
| Exact packaged candidate | PASS | 53105751454/164448426832, isolated runtime no synthetic/production role membership and original-verified independent restore; not deployed. |
| Runtime readiness/throughput/production | NOT TESTED | RolePool remains disabled library primitive. |

### 025 disabled composition and freshness supervisor (candidate)

| Evidence | Status | Scope |
|---|---|---|
| Total role budget, distinct expected roles and single supervisor | PASS | Hardened actual invalid/duplicate role, UTF8 byte/NUL, reserve/overflow checks before opens; one supervisor claim, strict compile-negative constructors unavailable. |
| Fresh independent role probes during work saturation and actual failure/recovery | PASS | Hardened actual four held work PIDs + three separate reserved role probes; immediate Busy no callback. Marked exact idle reserved PID terminated + synthetic login NOLOGIN, zero prior connector failures, observed actual new failed connection then LOGIN restored and fresh reserved PID with unaffected work PIDs. ACL probe scope only. |
| Monotonic stale unknown, read-only snapshot fanout and supervisor scope | PASS | Actual completed observation only, blocked first unknown, age≥700ms stale unknown, 100 snapshots no callback/PID growth, deliberate negative probe fresh failure dominates missing then expires; cancel/join/restart, linked worker failure closes roles. Test policy only, not SLO. |
| Exact clean remote regression and CI | PARTIAL | Hardened full local exit0, five new actual cases16 typed/0;52/0+400/schema9/prior ordinary and production100,20 repeat/35 restored/hosted/MVP. Exact remote full repeat/four CI required. |
| Runtime/host/throughput | NOT TESTED | No runtime hook or production thresholds. |

### 025 exact final CI (isolated)

| Evidence | Status | Scope |
|---|---|---|
| Exact clean local + native and target Stack | PASS | 4182e2d full prior regression, five actual composition/readiness cases16 typed/0, exact 023 smoke/guard; run53108808461 jobs164457890405 / 164457890152 / 164457890466 all green. |
| Exact packaged candidate | PASS | 53108808416/164457890098, isolated runtime no synthetic/production role membership and original-verified independent restore; not deployed. |
| Independent frontend actual virtual WebAuthn | PASS | e2c587ff, branch genesis/prod-webauthn-integration run53107686876 jobs164454416333/164454416557 green, real Chromium143.0.7499.4/SWA14.2.1/14.2.0 exact backend309dd2a + schema,2 owners/5 committed digest/provenance,15+/29− and cleanup. Not physical/host/recovery/production. |
| Runtime readiness/concurrent capacity/host | NOT TESTED | RoleComposition remains disabled library primitive. |

### 026 isolated internal production archive HTTP (candidate)

| Evidence | Status | Scope |
|---|---|---|
| Legacy slot compatibility / production role key and route boundary | PASS | Actual previous hosted/MVP regressions, canonical archive-only key/duplicate/framing/browser/entry/legacy/dual denials, exact wrong connector valid production bearer sanitized503/no fallback or mutation, raw constructors compile-negative. |
| Two owner HTTP receipt/read/delta/snapshot plus independent committed state | PASS | Actual live independent donors, 201/200 stable receipt and exact original, scoped collision/foreign/delta-vs-snapshot purpose, same-owner established shared recovery/export manifest with independently enforced expired entitlement, frozen append/resume; independently verified six exact new original/receipt/change rows and retained state/entitlement fingerprints. |
| Body bounds/admission/revoke/fault and snapshot-only readiness | PASS | Actual known/chunked limit, both work leases2/bearer0 and role PIDs3/2/1 independently observed before 503 third/ready200; actual deadline/explicit retry/abort and independent typed revoke during body, surviving token. Actual ready negative/stale503/recovery200; 100 repeated key-only requests no role PID/callback fanout. |
| Exact clean remote regression and CI | PARTIAL | Final full local candidate exit0 (3 new actual cases19 typed/0,52/0+400/schema9/prior ordinary and production100/20repeat/35 restored/hosted/MVP); exact full repeat and four CI required. |
| Runtime/production key rotation, TLS/host/wider security/concurrent throughput | NOT TESTED | No runtime/executable route, actual host or public deployment. |

### 026 exact final CI (isolated)

| Evidence | Status | Scope |
|---|---|---|
| Exact clean local + native and target Stack | PASS | f0468d6 full prior regression,3 new actual internal archive HTTP cases19 typed/0 and exact 023 guard/smoke; run53112691193 jobs164469944401 / 164469944079 / 164469944324. |
| Exact packaged candidate | PASS | 53112691285/164469944409, isolated no production membership and original-verified independent restore; not deployed. |
| Runtime/actual throughput/host | NOT TESTED | Disabled internal archive WAI composition. |

### 027 measured isolated role-budget workload (candidate)

| Evidence | Status | Scope |
|---|---|---|
| Actual primary offered ramp and observed admission/backpressure metrics | PASS | Corrected hardened full local: 18 phases570 offered22 success548×503, admitted540/direct refusal30/post-admission503518 (cause unmeasured), no transport/other; actual client/WAI/admission, separate class percentiles, CPU/RSS/PIDs/toolchain. Full JSON evidence. No 100 admitted or SLO claim. |
| Explicit serial recovery and independent 100 owner persisted integrity/foreign scope | PASS | Actual 548 explicit recovery attempts/548 logical successes,100 foreign404+200 live positive donors; preflight disjoint range all0, independently exact 192 each original/state/receipt/change, all prior hashes unchanged. |
| Actual lock timeout/blocked PID termination under concurrent neighbor and readiness | PASS | Observed exact synthetic blocked PID/holder, target503 1006.574ms timeout and27.745ms terminated, neighbor/readiness200, no partial row/state/receipt/change and explicit same-ID201/replay200 exact read. |
| Exact clean remote regression and CI | PARTIAL | Corrected hardened full local exit0,20 typed/0+52/0+400/schema9, prior tenants and20repeat/35 restored/hosted/MVP; exact remote four CI required. |
| Production host capacity/SLO/24h soak | NOT TESTED | No production cap or actual host change. |

027 exact corrected 5fe7a206: clean local and all four CI **PASS**, native and target each actual typed20/0 and exact 192 each original/state/receipt/change, all prior fixtures and role cleanup. Full exact local/native/target metrics [here](PERFORMANCE_BASELINE.md). Previous target compile failure documented and fixed local binder only. Production throughput/host/soak `NOT TESTED`.

### 028 optional max-one bearer FIFO, actual aggregate cause comparison

| Evidence | Status | Scope |
|---|---|---|
| Bounded FIFO/no steal/timeout/cancel/close/probe independence | PASS | Actual marked restricted role tests max1, third fail-fast/full without callback, queued first gets returning PID while challenger races, independent reserved probe, cancellation/held deadline cleanup, later success, closed waiter no callback and drain. No exhaustive scheduling or total network deadline. |
| Exact per-role aggregate outcome observer | PASS | Actual Used/Busy/Unavailable/Closed/Exception, wrong restricted connector no callback, callback exception rethrown, no fallback/replay. Terminal counts vs residual503 only on valid measured read/account. |
| Repeated same-data read/account comparison | PASS | Pinned local 24 phases/760 primary each, fail-fast33/727 (110 outer+617 Bearer Busy); FIFO51/709 (709 outer,21 enqueued/granted), residual0 and no transport/other, serial recoveries727/709 first-success. Both variants 100 foreign+200 live donors, ten exact unchanged tables and zero role backends. [Actual per-phase data and limits](ADR-004-BOUNDED-BEARER-FIFO.md). |
| Exact remote regressions | PARTIAL | Full candidate25/0+52/0+400/schema9/ordinary/prod100/20repeat/35 restored/hosted/MVP exit0; wait policy compile-negative separately, exact clean repeat/four CI pending. |
| Production SLO/capacity and sustained open-loop mixed traffic | NOT TESTED | Prior burst mainly moves refusal from bearer to outer cap; no production recommendation. Next independent arrivals/logical deadlines and separate no-retry/jittered arms. |

028 exact a7beb55 full clean local/native/target/adapter/package PASS, both actual25/0 and all ten unchanged fingerprints/no role backends. All three exact environments independently measured, full redacted phase files in [ADR-004](ADR-004-BOUNDED-BEARER-FIFO.md). No production throughput/wait acceptance.

### 029 independently paced mixed synthetic traffic

| Evidence | Status | Scope |
|---|---|---|
| Absolute independent arrival schedule, nonblocking worker limit and logical deadline accounting | PASS | Deterministic no-network pre-start/post-connect no-send, separate terminal/response/drop accounting; actual 2720 planned/launched/logical sends,2762 actual sent attempts, zero driver drops/late/no-send/transport/other. Four arms at 5/20/60 logical/s 8s with caps unchanged. |
| Actual first vs within-deadline logical success, explicit bounded retry and queue age | PASS | Hardened at60 468/468,462/462,458/478,467/480 respective fast/FIFO no-retry and jitter; 42 extra total explicit retries, no hidden replay. Exact per-op N, planned/attempt response/decision latency, queue age and role attribution plus readiness/RSS/PIDs. [ADR-005](ADR-005-PACED-MIXED-WORKLOAD.md). |
| Independent durable archive integrity/readback | PASS | 912 send-attempted writes,899 durable exact originals/state/receipt/change,899 separate HTTP exact readbacks,0 unacknowledged and13 non-durable failures; exact per-owner contiguous commit sequence, retained hashes/foreign probe and role cleanup. |
| Exact clean remote regression and all four CI | PARTIAL | Hardened full pinned candidate exit0,26/0+52/0+400/schema9/ordinary/prod100/20repeat/35 restored/hosted/MVP; exact remote pending. |
| Host capacity/production SLO/24h soak | NOT TESTED | Finite paced lab ~96s plus drain/readback, state carry-over and measured environments. No live config change or policy activation. |
