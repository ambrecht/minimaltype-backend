# ALPHA-01 release packaging work package — Code Quality Guide evidence

Base: `6328e183580f0060fcc1eb06a98ebf779ec2fffb`. The runtime implementation
and migration 011 arrive in the corresponding separately reviewed work package.
This package adds reproducible hosted Linux-amd64 packaging, guarded isolated
database provisioning, backup and recovery. No change to business logic or
historical lab/production databases. No secrets or compiled artifacts in Git.

## Executed on the cloud computer

- Verified remote `main` and absence of remote Alpha branch at task start.
- Read AGENTS and Code Quality Guide fully, examined existing SQL migration
  manifests, identity grants, test/recovery scripts, stack and build CI.
- Verified Docker Registry platform-specific Debian 13-slim and PostgreSQL
  17.12-trixie amd64 digests used by release Dockerfile and Compose.
- `bash -n` for all new shell scripts; Python YAML parsing for both compose
  and workflow. `git diff --check`.
- Actual pinned native PostgreSQL 17.12 on this Debian cloud; two isolated
  loopback clusters (no connection to Hetzner). The real migration runner
  applied all 11 manifest-checked migrations and both runtime logins verified;
  repeat succeeded. The local harness adjusted deployment mount paths and DB
  host/port only to avoid needing Docker. It generated a synthetic UTF-8
  original, snapshot-dumped it with an independent SHA-256 manifest, then
  restored into a separate fresh cluster and compared the manifest byte for
  byte and against the independently calculated original hash. Role isolation
  passed. The first restore reproduced a PostgreSQL 17 GRANTED BY error when
  the restore bootstrap role was differently named. Fixed by initializing as
  `alpha_admin` and omitting only the one pre-existing CREATE ROLE statement;
  restored all other roles, grants, ACL and original integrity successfully.
- Owner recovery SQL verified with fresh synthetic token and old test
  credential/session: same owner UUID, original manifest unchanged, previous
  credential removed and session revoked, new bootstrap SHA-256 persisted.
  The local harness bypassed only interactive TTY input for this synthetic
  test; the deployable script retains confirmation and non-echoing input.
- All native ephemeral source/restore clusters were shut down; no server or
  actual account was contacted. The synthetic test did not simulate a real
  passkey; acceptance of WebAuthn is a separate integration work package.

## CI and release gates

This cloud machine has no Docker daemon; exact container build, image launch,
Compose health, restart, backup and fresh container restore are scheduled in
branch-scoped `alpha-release.yml`. It builds the exact GHC 9.10.3 Stack target,
checks binary architecture/dependencies, packages and executes the dedicated
runtime under the specified memory limits, tests denied anonymous readiness,
repeat migration, restart and synthetic original recovery. Upload occurs
only on success. A pending CI job is not a passed result. A successful CI job
is not approval to deploy. Actual Nginx config test, TLS ingress, server memory
and physical founder/device acceptance remain open until approved cutover.
External backup encryption/export tooling is provided; external storage,
recipient verification and decryption/restore acceptance are not configured.

## Definition of done / review notes

Scope and contracts reviewed; explicit readable operation names and narrow
responsibilities. No new application abstraction or changed API/schema here.
Isolation and local WRITE/Originalintegrität preserved. Migration and backup
side effects are explicit and guarded; no production action or public MVP.
Expected errors are sanitized, migration SHA-256 and pending ledger prevent
risky replay. Runtime admin credentials excluded. Restore execution evidence
above vs open complete integration gates clearly separated. Build artifacts
contain only allowlisted deployment files, migration SQL, compiled hosted
binary/image and manifest. One-passkey Alpha is a restricted test; second
independent recovery credential and measured server operations remain gates
before real manuscripts.
