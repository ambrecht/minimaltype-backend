# minimalType Backend

Functional backend foundation for a local-first writing instrument. Haskell, Servant and PostgreSQL. Write first. Everything else can wait.

## Status: experimental foundation — not production-ready

- Typed original/session/operation identities; exact Unicode original text, SHA-256, separate search projection.
- Strict JSON archive request decoding; duplicate/unknown fields and invalid surrogate/code-unit limits tested.
- PostgreSQL transactional archive, typed idempotent receipts, commit-ordered internal change windows, permanent archive references.
- Recoverable, chunked search indexing after original commit; actual hashed-token identity verification and separate read/write/sync capabilities.
- Loopback-only Servant health endpoint. **Private HTTP routes, account issuance/recovery, snapshot/opaque cursors, cloud adapter integration, production migration, billing and LIVE are not enabled.** No production data or secrets included.

`contracts/` contains the versioned proposed API contract and synthetic fixtures. Four staged migrations were applied to disposable PostgreSQL, including nonempty archive reference upgrade. Real auth-role token lookup is tested internally, not exposed to HTTP. Purge/snapshot cleanup and release migrations remain gated. The local writing app remains independent.

## Reproduction

Use a disposable Debian 13 x86_64 development environment (no system package installation). `scripts/provision-lab.sh` obtains pinned official packages, verifies checksums, and extracts them in `/tmp`. Then `scripts/run-native-lab.sh` builds with native GHC packages, creates a fresh throwaway PostgreSQL cluster on 127.0.0.1:58717 (isolated synthetic DB only), applies schema, tests role scopes and archive races, runs health endpoint, stops and removes cluster. Never use existing or production databases with these scripts. GHC 9.6.6 / PostgreSQL 17.12 lab; `stack.yaml` pins LTS 24.71 for the target toolchain, which remains a separate build gate. The `.cabal` file supports the chosen library range. Contract fixture check: `python3 contracts/contract-tests/test_schemas.py` (jsonschema required).

See `docs/HARDENING.md` (29 Hspec examples; 200 generated property cases) and historical `docs/FOUNDATION.md` for executed evidence and remaining work. No live service or paid infrastructure is provisioned by this repository.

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
