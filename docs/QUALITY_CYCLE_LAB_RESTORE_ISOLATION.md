# LAB-RESTORE-ISOLATION — synthetic restore listener

**Base:** release candidate `33a8a665032c2f1b12e4fc2c36bfa0d9f6ca0214` (runtime remains unchanged). Branch is for laboratory reliability, not a new hosted release.

## Finding and evidence

Frontend [CI run 52902594808](https://github.com/ambrecht/minimalType/actions/runs/52902594808), initial integration attempt: 52 native examples and private HTTP, sync and security checks passed; the fresh restore-cluster `pg_ctl start` failed after the synthetic dump. Its startup log had been removed by cleanup, so the exact cause of that run is unknown. The restore script hard-coded TCP 58718, within the Linux ephemeral range and shared with a separate MVP lab.

Using the exact signed Debian snapshot packages and PostgreSQL 17.12 binaries, an intentional occupied 58718 caused actual `Address already in use` and `pg_ctl` startup failure. Isolated PostgreSQL restore using another loopback port succeeded and verified exact SHA-256 of synthetic UTF-8/CRLF original bytes. A Unix-domain-only approach is unsuitable for the current cloud sandbox, which explicitly refused Unix socket creation; no system restrictions were changed.

## Implementation and regression

- Select a local free candidate using the OS. A race remains between releasing the reservation and PostgreSQL binding, so retry at most three times **only** on an actual bind collision. An unrelated startup failure or a still-running cluster is not replayed.
- Print the synthetic startup log before cleanup; verify the new endpoint's actual cluster directory before any SQL restore. Preserve the source marker, database ownership/roles, original fingerprint comparison and failed/truncated dump checks.
- Concrete helper `scripts/restore-lab-listener.sh` has explicit arguments and a single optional collision-regression candidate; no generalized pool or production listener change.
- `bash scripts/test-restore-port-collision.sh` creates two disposable clusters and a synthetic port blocker. The final implementation passed locally on the pinned PostgreSQL 17.12: forced bind failure, bounded retry, exact dump/restore original SHA-256, verified data directory, blocker preserved and clusters cleaned up. Shell syntax checks passed.
- Native laboratory CI includes this focused regression and the full existing native/target/adapter tests on this branch. Exact final CI status remains a gate.

## Quality review

Code Quality Guide v1.0 fully consulted; names and errors describe the concrete resource lifecycle, private original data is never read, no new dependencies, SQL contract, migrations, runtime, hosted release or server changes. The first CI startup failure is **consistent with** a collision, not proven to have the same cause: the retained startup log now makes future diagnosis possible. The installed Alpha release and previous release artifact stay intact. The tested helper supports PostgreSQL lab processes only; production addresses and configuration are not affected.

No public app deployment, no real data, no actual owner backup or physical-device claim.
