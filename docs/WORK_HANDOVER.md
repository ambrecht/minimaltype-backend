# Work handover — prior backend work frozen

**Checked 2027-01-01. Scope:** read-only evidence review and this documentation-only handover. This is not a production release or authorization to deploy, migrate a live database, change infrastructure or access real manuscripts. No production service was modified.

## Exact repository state

Repository: [ambrecht/minimaltype-backend](https://github.com/ambrecht/minimaltype-backend).

| Ref | Verified commit | State |
| --- | --- | --- |
| `main` | `6328e183580f0060fcc1eb06a98ebf779ec2fffb` | Preserved prior MVP foundation. Not a current hosted-release attestation. |
| `genesis/alpha-01` | `33a8a665032c2f1b12e4fc2c36bfa0d9f6ca0214` | Latest prior alpha runtime candidate; REL-EXIT-02. |
| `genesis/lab-restore-isolation` | `f2720797aee884ce99a93cb6a84382affa873165` | Six commits ahead, zero behind the alpha base. Synthetic restore reliability only; not merged here. |
| `genesis/work-handover-2027-01-01` | Base `33a8a665032c2f1b12e4fc2c36bfa0d9f6ca0214` | Documentation-only handover branch. |

The laboratory branch differs solely in `.github/workflows/native-lab.yml`, `docs/QUALITY_CYCLE_LAB_RESTORE_ISOLATION.md`, `scripts/restore-lab-listener.sh`, `scripts/test-restore-port-collision.sh` and `scripts/verify-lab-restore.sh`. No runtime or migration change is part of it.

No backend working checkout was present among the Git repositories in the connected cloud workspace (the available checkouts belong to the separate photographic-film workstream). No local backend edit was made; cleanliness of other historical or inaccessible environments is unknown. The remote refs above are the durable continuation points.

## Existing work and authoritative documentation

Read `AGENTS.md` and [Code Quality Guide](CODE_QUALITY_GUIDE.md) before touching code. Preserve the existing Haskell modular monolith, typed API contracts, PostgreSQL transactions/constraints and migration ledger. Maintain capability-based authenticated ownership, role separation, strict wire contracts, immutable originals, sober error reporting, local-first data durability and independent verification; do not introduce shortcuts.

- [Alpha release evidence](ALPHA01_RELEASE_EVIDENCE.md) and [operations](ALPHA01_OPERATIONS.md) describe pinned target/runtime dependencies, health/readiness and restricted database roles. The documented Alpha has 11 migrations; an older README description is not authoritative for this branch. Existing private alpha evidence concerns the provisioned owner, not a proven general multi-user public product.
- [REL-EXIT-02](QUALITY_CYCLE_REL_EXIT_02.md): owner-scoped `GET /api/v1/export/snapshot` uses `ExportOwnArchive`, including expired cloud access, separately from paid synchronization. Frozen snapshot and signed cursor contracts preserve immutable originals. No new migration, retention or deletion mechanism was introduced. A frontend BFF must explicitly admit the endpoint. Contracts are in `contracts/openapi.yaml` and `contracts/docs/`.
- [Backup/restore](ALPHA01_BACKUP_RESTORE.md): synthetic dump/restore and content integrity were demonstrated; do not equate this with a verified off-host encrypted backup, actual disaster recovery or measured real RPO/RTO.
- [Laboratory restore isolation](https://github.com/ambrecht/minimaltype-backend/blob/f2720797aee884ce99a93cb6a84382affa873165/docs/QUALITY_CYCLE_LAB_RESTORE_ISOLATION.md): the original CI restore-startup cause was unknown due deleted logs, though collision was reproduced separately. Listener selection, bounded actual-collision-only retry, directory verification, retained synthetic diagnostics and collision regression were added without changing production addresses.

## Verified CI evidence (exact commit, historical)

The current handover checked GitHub Actions run metadata and job conclusions, not a new local execution.

| Exact commit | Run | Observed jobs | Result |
| --- | --- | --- | --- |
| `33a8a665` | [52806802749](https://github.com/ambrecht/minimaltype-backend/actions/runs/52806802749) | test, target-stack, adapter | success |
| `33a8a665` | [52806802942](https://github.com/ambrecht/minimaltype-backend/actions/runs/52806802942) | build-and-test | success |
| `f2720797` | [52904713095](https://github.com/ambrecht/minimaltype-backend/actions/runs/52904713095) | test, target-stack, adapter | success |

Prior documented REL-EXIT-02 synthetic evidence: 52 native Hspec examples, 400 property examples, strict source/format and nine schema tests, native PostgreSQL 17.12 integration, 27-table backup/restore and integrity/capability checks. Refer to the cycle report for environment distinctions (including local GHC 9.6.6 versus target-stack CI) and exact methodology. No current handover run claims those tests were executed again. No manual physical-device, actual-host, real-owner or live load/security/restore checks were performed. Docs-only change requires no new runtime certification.

## Open production-readiness gates (not accepted)

1. Establish exact current deployed backend image/configuration, ingress/TLS, frontend BFF and contracts; hosted deployment and operations have not been independently attested in this closure. Verify authenticated real-origin owner save/receipt/independent read with separately authorized synthetic data and device/profile recovery; do not bypass authentication, CSRF, TLS or entitlements.
2. Review native/target gates and the isolated restore change before integrating it; continue to use disposable synthetic PostgreSQL clusters. Validate off-host encrypted backup, controlled decryption/restore, read-back hashes, fail-closed access and operational runbooks in an explicitly isolated environment. RPO 24h / RTO 2h remain hypotheses until measured.
3. Audit actual multi-user ownership, negative cross-owner access, transactional retry/idempotency and sync snapshot integrity at each boundary; single-owner acceptance is insufficient for a public multi-tenant service. Review migration provenance, constraints, application DB privileges and recovery/rollback. Do not copy real data or credentials into tests, logs or reports.
4. Review observability with redaction, dependency pinning, supply chain, rate/resource limits, performance baseline and failure handling. Record real results separately from static inspection; no live load/security probing without an approved isolated target.
5. Review regulatory/product gates (data export, retention/deletion policy, consent, billing and public publication/LIVE isolation) before enabling any new public service. Never equate a green build or synthetic tests with actual production acceptance.

## How to resume

After explicit authorization to start the new production-readiness workstream, fetch both repositories and exact refs above into a dedicated clean checkout; confirm status and remote SHA. Read the quality guide and cycle evidence, inspect the existing architecture and tests, establish a new isolated development branch from the verified appropriate alpha base, and independently review the lab-only delta before selectively integrating it. Do not merge this documentation branch into production as an instruction to release.

Use existing workflows and pinned native/target-stack harnesses rather than adding redundant infrastructure. Start with a current feature/gate inventory and reproducible baseline, then a small bounded highest-priority reliability/security improvement and targeted regressions. Record exact baseline/result SHA, commands, actual pass/fail/not-run, blockers, rollback and independently verified deployment status. Protect all local/user originals. Stop on destructive migration, real data risk, ambiguous deployment permission or paid infrastructure changes; request explicit approval for production actions.

**Closure status:** previous backend audit and synthetic lab work preserved as separate exact remote commits; no new runtime work, migration, deployment or production-readiness task started by this handover.
