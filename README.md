# minimalType Backend

Functional backend foundation for a local-first writing instrument. Haskell, Servant and PostgreSQL. Write first. Everything else can wait.

## Status: experimental foundation — not production-ready

- Typed original/session/operation identities; exact Unicode original text, SHA-256, separate search projection.
- Strict JSON archive request decoding; duplicate/unknown fields and invalid surrogate/code-unit limits tested.
- PostgreSQL transactional archive, typed idempotent receipts, commit-ordered internal change windows, permanent archive references.
- Recoverable, chunked search indexing after original commit; actual hashed-token identity verification and separate read/write/sync capabilities.
- Loopback-only Servant health endpoint. **Private HTTP routes, account issuance/recovery, snapshot/opaque cursors, cloud adapter integration, production migration, billing and LIVE are not enabled.** No production data or secrets included.

`contracts/` contains the versioned proposed API contract and synthetic fixtures. Nine staged migrations were applied to disposable PostgreSQL, including nonempty archive reference upgrade. Verified-email challenge and session issuance are tested internally, not exposed to HTTP or an actual email provider. Purge/snapshot cleanup and release migrations remain gated. The local writing app remains independent.

## Reproduction

Use a disposable Debian 13 x86_64 development environment (no system package installation). `scripts/provision-lab.sh` obtains pinned official packages, verifies checksums, and extracts them in `/tmp`. Then `scripts/run-native-lab.sh` builds with native GHC packages, creates a fresh throwaway PostgreSQL cluster on 127.0.0.1:58717 (isolated synthetic DB only), applies schema, tests role scopes and archive races, runs health endpoint, stops and removes cluster. Never use existing or production databases with these scripts. GHC 9.6.6 / PostgreSQL 17.12 lab; `stack.yaml` pins LTS 24.71 for the target toolchain, which passed all three CI jobs for 6ea33ff (run 52585127746) and remains a mandatory gate for every new candidate. The `.cabal` file supports the chosen library range. Contract fixture check: `python3 contracts/contract-tests/test_schemas.py` (jsonschema required).

See [CQ-005A](docs/QUALITY_CYCLE_CQ-005.md) and [CQ-006](docs/QUALITY_CYCLE_CQ-006.md) for updated evidence (34 Hspec examples, 300 generated property cases and role/recovery checks; BE-D01 extends the verified suite to 43 examples and 23-table recovery), and historical `docs/HARDENING.md` and `docs/FOUNDATION.md` for earlier work. See [BE-D01](docs/QUALITY_CYCLE_BE-D01.md) for controlled identity issuance and remaining gates. [BE-D02](docs/QUALITY_CYCLE_BE-D02.md) verifies an isolated bounded maintenance capability, with no scheduled cleanup or production operation. [BE-D03](docs/QUALITY_CYCLE_BE-D03.md) adds and exercises private identity HTTP in a separate loopback-only test suite; the normal executable remains health-only. No real mail provider or production BFF is configured. [BE-D03-T01](docs/QUALITY_CYCLE_BE-D03-T01.md) corrects the issued P0 deadline to fixed 168-hour validity without refresh. [BE-E01](docs/QUALITY_CYCLE_BE-E01.md) adds the isolated Servant private account/archive vertical slice, complete typed session read and owner-scoped transaction entrypoint. Actual HTTP synthetic tests exercise login, account, archive, exact read and logout; production executable remains health-only. No live service or paid infrastructure is provisioned by this repository.

## Mandatory engineering standard

Read [docs/CODE_QUALITY_GUIDE.md](docs/CODE_QUALITY_GUIDE.md) in full before every
development task, review or refactor. The [quality backlog](docs/CODE_QUALITY_BACKLOG.md)
tracks confirmed issues separately from open implementation and release gates.
The [BE-Q01 report](docs/QUALITY_CYCLE_BE-Q01.md) records the first audit and actual tests.

The isolated TypeScript probe has its own locked development tools:
`cd contracts/adapter && npm ci --ignore-scripts --no-audit --no-fund && npm run format:check && npm run typecheck && npm test`.
These checks do not imply production frontend integration.

### Haskell format and target toolchain

`scripts/provision-lab.sh` now installs the one pinned Ormolu 0.7.2.0 formatter
from the same signed and hash-checked Debian package snapshot.
Run `scripts/check-haskell-format.sh check` (or `inplace` for the mechanical format).
The supplemental native compiler gate remains unchanged in scope.
For the target GHC 9.10.3 / LTS24.71 build, run
`scripts/provision-stack.sh && scripts/run-native-lab.sh --target-stack`.
This requires a disposable Debian 13 x86_64 environment, enough storage for
the target compiler and dependencies, and GitHub/Hackage access. No system
compiler is used; `stack.yaml.lock` pins the snapshot and writes are forbidden.
The independent CI job executes the same synthetic fixtures and health check.
See [CQ-004](docs/QUALITY_CYCLE_CQ-004.md) for verified scope and open gates.

### Synthetic migration and recovery acceptance

The lab runner now verifies `migrations/manifest.sha256`, rejects drift and
out-of-order/pending entries, exercises a deliberately interrupted upgrade, and
runs the same core tests before a fresh-cluster backup/restore drill.
See [CQ-006](docs/QUALITY_CYCLE_CQ-006.md).
This is isolated proof over synthetic data only. It is not approval to migrate
or back up a production system.
