# GENESIS Production Readiness — phase 0 baseline

Date: 2027-01-01. Release status: **NOT_READY**. This branch is an isolated development effort; no change to the actual hosted server or production frontend is authorized by this document.

## Repository, CI and reproducibility

| Reference | Verified source SHA | Status |
| --- | --- | --- |
| main | 6328e183580f0060fcc1eb06a98ebf779ec2fffb | MVP baseline preserved |
| genesis/alpha-01 | 33a8a665032c2f1b12e4fc2c36bfa0d9f6ca0214 | private hosted Alpha candidate, REL-EXIT-02 |
| genesis/lab-restore-isolation | f2720797aee884ce99a93cb6a84382affa873165 | six descendants, five files, no runtime delta |
| genesis/work-handover-2027-01-01 | c85fa9f23dd506210a0762442f7546076241a3ef | separately preserved prior handover |
| genesis/production-readiness | 951a32c4c4462b0498355f3a5f0ca43a584eacd6 | initial source and CI tracking commit |

Exact alpha is ancestor of lab. Reviewed all five changed files: bounded OS-assigned loopback restore listener, retry only diagnosed bind collision (maximum three attempts), dedicated synthetic cluster identity verified before restore, startup diagnostic retained, focused real collision/restore SHA comparison, workflow and report. Adopted the tested lab history as a fast-forward ancestor rather than rebasing or changing existing branches. The only additional runtime-adjacent change is exact branch permission for existing isolated CI tests and candidate packaging; this does not change compiled application, migration or deployment configuration. Compare `git diff 33a8a665..f2720797` and `git diff f2720797..951a32c4c4462b0498355f3a5f0ca43a584eacd6`. No open PRs/issues at audit.

Reviewed repository instructions and Code Quality Guide, README, foundation/hardening and quality cycles, deployment, backup and operations, contracts, app/HTTP/DB boundary, Haskell identity, writing, sync, search and entitlements, migrations and grants, scripts, unit/property/SQL/HTTP tests, CI and matching Alpha BFF source. Older docs are dated evidence, not proof of actual installed release. The repository has eleven manifest-checked migrations, 27 historically restored tables, 49 source/test files (7,215 lines at source baseline), modular monolith with the intentional laboratory/hosted executable separation. See [architecture](ARCHITECTURE.md).

Pinned Stack LTS 24.71/GHC 9.10.3 snapshot with lock digest; pinned Debian signed snapshot package hashes for native GHC 9.6.6 and PostgreSQL 17.12. Cabal warns/errors strictly: `-Wall -Wcompat -Wincomplete-patterns -Werror`. Compose PG 17.12 platform digest and Linux-amd64 artifact CI; public CI checks Docker candidate, not hosting. Adapter Node 24.24.0 and lockfile, actions pinned to commit SHAs.

Historical exact evidence:
- Alpha native [52806802749](https://github.com/ambrecht/minimaltype-backend/actions/runs/52806802749): test, target-stack, adapter each success; alpha package [52806802942](https://github.com/ambrecht/minimaltype-backend/actions/runs/52806802942): build-and-test success.
- Lab [52904713095](https://github.com/ambrecht/minimaltype-backend/actions/runs/52904713095): test/target-stack/adapter success, collision regression.
- [REL-EXIT-02](../QUALITY_CYCLE_REL_EXIT_02.md): actual earlier native 52 Hspec examples + 400 properties, 9 schema checks, 9 implemented-operation HTTP audit + 17 planned refused, 27-table restore; exact artifact CI above. These are isolated synthetic results, not full production tests.
- New branch source CI [53063108481](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108481) and package [53063108534](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108534) started for 951a32c4c4462b0498355f3a5f0ca43a584eacd6. Native test and adapter jobs completed success; target-stack and packaged-runtime job were in progress at document snapshot. Full workflow conclusions still pending. Native job [164312608967](https://github.com/ambrecht/minimaltype-backend/actions/runs/53063108481/job/164312608967) log: GHC 9.6.6, PG 17.12, forced occupied restore port retried and exact original restored, 52 Hspec examples/0 failures, four × 100 property tests, 9 schema tests, exact 27-table restore and 9 actual operations/17 planned refusals, hosted single-owner service tests and isolated instance lifecycle. Current local checkout verified clean at this SHA. Native runtime tools unavailable locally (GHC, Cabal, PostgreSQL, Docker absent); use pinned native CI and target stack, never claim local execution.
- Current fresh static/fixture execution in cloud, Linux x86_64 (2027-01-01, 951a32c4c4462b0498355f3a5f0ca43a584eacd6): all 11 migration file SHA-256 checks matched, `bash -n` individually on three restore scripts passed, `git diff --check f2720797..HEAD` exit 0, `python3 contracts/contract-tests/test_schemas.py` 9/9 passed.

## Frontend integration boundary (source only)

Alpha frontend `ambrecht/minimalType` branch `genesis/alpha-01` at `7b9fdd61b891716f87fb434b1c540b93f9eff42d` verified by GitHub. `server/alpha/passkeys.ts` performs actual SimpleWebAuthn verification with exact origin/RP, required UV, cross-origin rejection and stored credential; `server/alpha/transport.ts` fixes HTTPS target, independent CSRF/service secrets, secure host-only cookie, no redirects and bounded time/body; `app/api/alpha-cloud/[...path]/route.ts` checks origin and CSRF, explicit allowlist including export/snapshot. Frontend CI driver `tools/alpha01/build-ci-lab.sh` pins backend 33a8a665, asserts exact branch/SHA; do not broaden it without coordinated review, explicit new candidate pin and full synthetic browser tests. Other frontend branches are separate handoff scope. No frontend or live Vercel release changes here.

## Actual operational state

No authorized connected server session or host access was demonstrated in this cycle; no SSH probing, no production requests/security/load tests, no credential/real text reads. The actual live backend commit, image digest, live migrations, TLS/ingress, backup timer/external copies, resource use and actual WebAuthn origin/device acceptance remain BLOCKED awaiting legitimate read-only access and separately approved synthetic hosted acceptance. Source limits (not live measurements): Alpha DB 384 MiB/0.5 CPU, max_connections=12; runtime 512 MiB/0.5 CPU, two single slots, 16 admitted sockets. The old shared 2 GiB host is not used as a benchmark. See [risk register](RISK_REGISTER.md), [test matrix](TEST_MATRIX.md), [acceptance](ACCEPTANCE_CRITERIA.md).
