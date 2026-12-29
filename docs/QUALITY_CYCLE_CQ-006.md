# CQ-006 — Canonical migrations and fresh-cluster backup/restore

**Base:** 4eb290d59af216081198d7c777cebe14ecec715e.
**Scope:** isolated development laboratory only. Canonical migration file
integrity, a version/checksum ledger, an interrupted-upgrade negative test, and
a real PostgreSQL custom-format backup restored to a new disposable cluster.
No historical migration text, production configuration, API or domain code changed. The previous exact CQ-005A target CI 52557506419 passed all three jobs (GHC9.10.3, PG17.12, 34 examples, role probes).

## Canonical migration chain

The authoritative SQL is `migrations/001…005`; the immutable SHA-256 manifest
enumerates all five in order. The historical review copy in
`contracts/schema-review/001_core_schema.review.sql` is compared byte-for-byte
but never executed. The lab rejects changed/missing/unlisted files and
migration order gaps before applying SQL.

`scripts/lab-migrations.sh` is sourced only by the isolated runner at
127.0.0.1:58717. It accepts exactly two literal synthetic database names and checks
the migration-lab marker before history access. It stores position, filename,
digest and lifecycle in an admin-owned ledger. Applied entries must match the
verified ordered prefix. An already-applied matching file is explicitly skipped.
A persisted checksum mismatch, unknown entry or pending state stops the runner.

Important: the historical migration files already own their SQL transactions.
Instead of claiming that an external ledger write can be atomic with their
COMMIT, the runner commits a pending marker first and marks applied only after
psql succeeds. A crash at any ambiguous point requires manual inspection;
automatic destructive repair or DDL replay is forbidden. This is a conservative
lab prototype, not an authorized production migration tool. A production runner
still requires locking across independent processes, controlled roles, deployment
preflight, monitoring, explicit operator recovery and independent approval.
Hash pinning does not replace trusted Git history; a co-modified manifest and
SQL in a fresh database is not independent proof.

## Reproduced rollback and drift evidence

The live laboratory actually rejects a modified and unlisted SQL file,
out-of-order request, and tampered applied ledger checksum. It exercises
a nonempty incompatible synthetic history in a **second** disposable database:
migration 004 encounters an original without an archive-change reference and
raises the documented error. The added column is absent afterward (the file's
transaction rolled back); the original bytes remain, pending ledger row is
retained, and both replay and jumping to 005 are rejected. The separate valid
nonempty 004/005 upgrade and all identity security probes remain passing.

## Actual fresh-cluster recovery

The native/target runner seeds backup data through an existing real Hspec
archive-and-index workflow. It runs pg_dump in custom format and pg_dumpall
roles-only with no role passwords, then initializes a separate fresh cluster on
127.0.0.1:58718 and restores the roles and database using pg_restore
single-transaction and exit-on-error. Database ownership and ACLs are retained.

First actual recovery attempt failed restoring role memberships:
PostgreSQL said the original grantor lacked ADMIN OPTION on genesis_app.
The fresh cluster had been initialized with a different bootstrap identity.
The correction is to initialize with the same **synthetic** bootstrap role,
then omit exactly one CREATE ROLE statement for the already-created bootstrap
role. All role ALTER and GRANT statements, including grantors, are executed
unchanged with ON_ERROR_STOP. The filter requires exactly one match; no SQL
errors are suppressed. Real reruns passed.

The drill independently compares counts and SHA-256 canonical sorted row
fingerprints for **22 tables**, all schema DDL (only pg_dump's random
restrict/unrestrict guards removed), ownership/ACLs/policies, six login/definer
role attributes and runtime memberships including grantors. Role-denial probes
re-run after restore. The owner can read the original and durable receipt with
the expected original SHA-256; a different account cannot see the row.
A deliberately truncated dump fails restoration and leaves no partial genesis
schema in another empty recovery database. Both clusters and generated backup
artifacts are removed by cleanup. No password, manuscript, backup or production
database accessed or exported; all data synthetic.

Actual latest run used GHC 9.6.6 and PostgreSQL 17.12. Backup size 73,718 bytes
for this small synthetic fixture; this is not backup capacity/performance
evidence for real manuscripts. No production recovery time objective, encryption,
offsite backup, point-in-time recovery, operational retention or actual disaster
recovery policy is claimed.

## Primary sources actually consulted

- [PostgreSQL 17 pg_dump](https://www.postgresql.org/docs/17/app-pgdump.html):
  consistent logical export, custom format.
- [PostgreSQL 17 pg_dumpall](https://www.postgresql.org/docs/17/app-pg-dumpall.html):
  roles are cluster globals, roles-only and password exclusion.
- [PostgreSQL 17 pg_restore](https://www.postgresql.org/docs/17/app-pgrestore.html):
  restore object ownership/ACLs, single-transaction/exit-on-error behavior.

## Executed tests

- `scripts/run-native-lab.sh --randomize --seed 731711` (first restore-role failure
  reproduced, then corrected) and `--randomize --seed 148222`: 34 Hspec examples,
  3×100 property cases, real 1 selected seed/archive case, native PG migration,
  rollback, checksum, role, fresh-cluster restore, truncated backup, health PASS.
- Shell syntax checks, Ormolu check and strict source compile/negative identity
  constructor check, Python schema checks: see actual local logs.
- New target-stack CI must run these expanded fixtures on the exact new commit.
  Previous target-stack success cannot prove the new migration and restore.

## Guide §18 acceptance

| Criterion | Evidence/status |
| --- | --- |
| Current source, scope, contract | Exact base, guide digest, canonical migration and migration/sync/auth contracts checked. |
| Readable control flow and SQL | Named load/verify/apply/complete/restore/fingerprint steps; explicit negative cases. |
| Useful abstraction | One lab-only ledger and one separate recovery drill, no general migration framework. |
| Boundaries | No Haskell engine or interface changes; literal local endpoints and synthetic marker checks. |
| Original integrity, privacy and isolation | Exact stored byte/hash/receipt, owner scope, complete row and schema fingerprints after fresh-cluster restore. |
| Errors and effects | Fail closed on drift, missing history, pending entry and malformed backup. |
| Schema/API compatibility | Historical five migrations unchanged; lab-only public marker/ledger, no product API changes. |
| Actual verification | Native tests/restore passed; target CI must be observed. |
| Security/Privacy | No production credentials/data; restore role passwords omitted, files cleaned. |
| Risks/exceptions | Operational backup/migration approval and real data recovery remain open. |
| Documentation | This report and backlog maintained. |
| Diff/production | Small lab tooling and documentation only, no deployment. |

Next phase D: real synthetic identity challenge/issuance and revocation boundary;
no email provider or production service activation. CQ-006 delivers evidence
for the isolated lab, not a production migration/backup approval.
