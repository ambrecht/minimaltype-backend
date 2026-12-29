# minimalType Backend

Functional backend foundation for a local-first writing instrument.
Haskell, Servant and PostgreSQL. **Write first. Everything else can wait.**

## Current status: isolated development, not production-ready

Implemented means source is present; verified means an actual named test passed.
Nothing below implies an approved public release.

| Area | Actual state |
| --- | --- |
| Identity, fixed P0 token deadline, archive and full original read, owner-scoped transactions | Implemented and CI-verified on [BE-E01 5dcfe99](https://github.com/ambrecht/minimaltype-backend/actions/runs/52587405497). Six private HTTP operations in the separate synthetic laboratory. |
| HTTP admission, delivery independence, bounded reconnectable database slots, timeout/readiness/shutdown and OpenAPI audit | Implemented and CI-verified in [BE-E02](https://github.com/ambrecht/minimaltype-backend/actions/runs/52593242511); see [technical report](docs/QUALITY_CYCLE_BE-E02.md). |
| Ten versioned database migrations and fresh-cluster recovery | Nine migrations CI-verified at BE-E02; additive tenth migration and nonempty snapshot restore checked locally in F02. No production migration or backup approval. |
| Sync delta cursor and full typed changefeed | [BE-F01](docs/QUALITY_CYCLE_BE-F01.md): isolated authenticated GET, account/epoch/HMAC and freeze, [exact CI verified](https://github.com/ambrecht/minimaltype-backend/actions/runs/52595394638); actual frontend integration separate. |
| Snapshot/recovery across devices | [BE-F02](docs/QUALITY_CYCLE_BE-F02.md): bounded frozen manifests and actual HTTP recovery in isolated lab; [target CI verified](https://github.com/ambrecht/minimaltype-backend/actions/runs/52597925208); frontend integration remains separate. No compaction or purge. |
| Cloud adapter preparation | [BE-F03](docs/QUALITY_CYCLE_BE-F03.md): actual browser IndexedDB and synthetic HTTP bridge, exact frontend validator probe. Actual product BFF/UI, device acceptance and deployment not integrated/released. |
| REFINE, LIVE, Billing | Deferred independent product domains. |

The ordinary executable deliberately exposes only a loopback health endpoint.
The private Servant/WAI transport is exercised by the separate
`identity-http-tests` executable, never configured for public access.
The local writing app remains independent. No production data, private
manuscripts or credentials are included.

## MVP-0 synthetic development instance

[MVP-0 priorities](docs/MVP0_BACKLOG.md) and [MVP-001 start and security instructions](docs/QUALITY_CYCLE_MVP-001.md).
[Local runtime hardening and port settings](docs/QUALITY_CYCLE_MVP-001-H.md).
The separate local-only service is intentionally not the normal executable.
Do not place its synthetic mailbox or database in a hosted configuration.

## Reproduction

Use a disposable Debian 13 x86_64 development environment (no system package
installation required by the lab scripts). `scripts/provision-lab.sh` obtains
pinned official packages, verifies checksums, and extracts them in /tmp.
`scripts/run-native-lab.sh --randomize --seed 731711` (or 148222) builds on
the native GHC 9.6.6 / PostgreSQL 17.12 toolchain, starts a new throwaway
PostgreSQL cluster on 127.0.0.1:58717, applies the canonical migration chain,
runs domain, real isolated HTTP/role and fresh-cluster recovery tests, then
removes its clusters. Never point the scripts at an existing database.

`scripts/check-source.sh` enforces warnings and negative identity/transaction
constructor checks. `scripts/check-haskell-format.sh check` uses pinned Ormolu
0.7.2.0. `python3 contracts/contract-tests/test_schemas.py` validates fixtures
(requires jsonschema, also used by HTTP tests).

Target stack GHC 9.10.3 / LTS 24.71:
`scripts/provision-stack.sh && scripts/run-native-lab.sh --target-stack`.
This requires a disposable Debian 13 x86_64 environment, space for the
target compiler/dependencies and GitHub/Hackage access. No system compiler
is used; stack.yaml.lock pins the snapshot and writes are forbidden.
The independent CI job runs the same actual lab; each candidate requires
its own exact target-stack evidence.

The isolated TypeScript contract probe:
`cd contracts/adapter && npm ci --ignore-scripts --no-audit --no-fund && npm run format:check && npm run typecheck && npm test`.
These tests do not imply integration with the existing frontend.

## Mandatory engineering standard

Read [docs/CODE_QUALITY_GUIDE.md](docs/CODE_QUALITY_GUIDE.md) in full before
every development task, review or refactor.
The [quality backlog](docs/CODE_QUALITY_BACKLOG.md) distinguishes verified
behavior from historical findings and future release gates.

The canonical versioned API contract is [contracts/openapi.yaml](contracts/openapi.yaml);
its response schemas, error semantics and approved auth/sync documents
remain binding. The HTTP audit derives actual request/response checks from it.

Current reports: [BE-E02](docs/QUALITY_CYCLE_BE-E02.md),
[BE-E01](docs/QUALITY_CYCLE_BE-E01.md),
[BE-D03-T01](docs/QUALITY_CYCLE_BE-D03-T01.md).
Earlier work, including [CQ-006 migration/recovery](docs/QUALITY_CYCLE_CQ-006.md),
[CQ-005A privileges](docs/QUALITY_CYCLE_CQ-005.md) and
[CQ-004 target toolchain](docs/QUALITY_CYCLE_CQ-004.md), is preserved in
the historical reports. A new compile, test or release must be independently
verified rather than inferred from a historical result.
