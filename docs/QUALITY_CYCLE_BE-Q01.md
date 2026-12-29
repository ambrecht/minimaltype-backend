# BE-Q01 — Mandatory quality review and contract boundary hardening

## Task

Apply the complete mandatory [Code Quality Guide](CODE_QUALITY_GUIDE.md) v1.0.
Audit the current code, create prioritized [refactoring backlog](CODE_QUALITY_BACKLOG.md),
and correct reproducible P0 defects in the pure frontend adapter probes. Investigate
and correct the failed native CI bootstrap. No HTTP feature expansion in this cycle.

**Base:** 1a06707520e606111728b36d3a4f12ddc931b0ef
(the code-quality guide was added to the previous foundation commit).
**Guide:** d93784b726c425641fca1ba4f88ad70fbe5163ad.
The checked-in guide is unchanged.

## Changed modules / files

- `contracts/adapter/receipt.ts`: named local operation, receipt, stored original and
  DTO construction stages; network inputs typed unknown. Strict metadata, lifecycle and
  sequence checks; no changes to exact text, digest, numeric local ID, error categories
  for already-invalid requests or confirmation semantics.
- `contracts/adapter/sync.ts`: read and validate page/change structure; distinct context,
  ordering, high-water and callback steps. Only supported change fields reach application.
- `contracts/adapter/wire-validation.ts`: shared explicit primitive predicates.
- `contracts/contract-tests/*-boundaries.mjs`: actual runtime negative and positive tests.
- `contracts/adapter/{package.json,package-lock.json,tsconfig.json,.prettierrc.json}`:
  isolated development check tools (no production dependency). Prettier 3.6.2 MIT and
  TypeScript 5.9.3 Apache-2.0 from official npm distributions, pinned with integrity;
  `npm ci --ignore-scripts`. Both packages already have established project-relevant uses.
  No claim of comprehensive dependency vulnerability audit.
- Native provisioning exports pinned extracted shared library path before ghc-pkg; health
  test uses python3 explicitly. Workflow adds independent public standard-runner
  adapter format/type/test job pinned to official setup-node v4 commit and Node 24.24.0.
- AGENTS and quality backlog document the new mandatory review process.

## Reproduced defects

At base, running the same synthetic negative test suites yielded **4/8 receipt failures
and 3/5 sync failures**. Numeric/array sequences and malformed mapping UUIDs were
coerced by regex; malformed metadata and lifecycle were not validated, null metadata
raised an unrelated TypeError; unknown change kinds, invalid UUIDs and numeric revision
fields could reach the durable callback. Invalid opaque cursors were not bounded. These
are real defects in the standalone probes, not evidence of a deployed exploit.

The GitHub native workflow run 52546616990 at bfae25b failed before compiler tests,
with exact error `ghc-pkg: error while loading shared libraries: libnuma.so.1:
cannot open shared object file: No such file or directory`. The user-added guide
commit's run 52548350998 also failed. The native script previously relied on the
host library path during package recache. Corrected local provisioning now completes;
a new remote workflow outcome must be independently read back.

## Actual verification

Environment: isolated Linux x86_64; Node 24.24.0, TypeScript 5.9.3, Prettier 3.6.2,
GHC 9.6.6, PostgreSQL 17.12. All test inputs synthetic. No real account data.

| Executed command | Result |
| --- | --- |
| `cd contracts/adapter && npm ci --ignore-scripts --no-audit --no-fund` | PASS, 2 dev packages |
| `npm run format:check` | PASS, selected adapter sources/settings/new tests |
| `npm run typecheck` | PASS, strict noEmit |
| `npm test` | 13/13 runtime boundary tests PASS |
| `contracts/contract-tests/run-frontend-probe.sh <authorized local checkout>` | 13 reported actual frontend compatibility checks PASS; not deployed and not actual FD/IDB integration |
| `python3 contracts/contract-tests/test_schemas.py` | 9/9 PASS |
| `scripts/provision-lab.sh` | PASS, native tools recached and versions printed |
| `scripts/check-source.sh` | strict Haskell compile and negative forged context check PASS |
| `scripts/run-native-lab.sh --randomize --seed 731711` | 29 Hspec examples PASS, 2 QuickCheck properties x100, real localhost Servant health PASS |
| workflow YAML parse and shell syntax | PASS |

No schema or migration modified. Exact same approved wire contract; strict consumers
reject previously improperly accepted malformed input while allowing compatible additive
properties. No new network, database or WRITE dependencies in the probes.
 
## Guide §18 acceptance checks

| Check | Evidence / status |
| --- | --- |
| Actual current source and contract | PASS. Exact base, guide digest, producer schemas and synthetic fixtures inspected. |
| Concrete reason, limited scope | PASS. Two reproduced adapter boundary defects and one CI bootstrap fault. |
| Names, formats, types, control flow | PASS for touched adapter files and new tests; named business flow, pinned format and strict TypeScript executed. Historical Haskell remains in backlog. |
| Simple justified abstraction | PASS. Shared wire primitives used by both probes, no new runtime framework. |
| Module boundaries | PASS. Pure adapter and DB/WRITE separation unchanged. |
| Integrity, account isolation, local WRITE | PASS within scope. Actual synthetic byte/owner checks and native tests; no production integration or WRITE mutation. |
| Explicit errors and effects | PASS. Unknown data rejected before callback, known error strings, callback failure propagated. |
| API/schema/migration compatibility | PASS. No schema/migration edits; frontend probe and shared fixtures actually exercised. |
| Relevant tests actually executed | PASS locally as above; remote CI result and target Stack build OPEN. |
| Security/data protection/regression | PASS within scope; no raw private input collected; release security gates remain. |
| Risks/exceptions | OPEN clearly documented in backlog. |
| Documentation | PASS. Guide linked and prioritized backlog maintained. |
| Diff hygiene | Reviewed; no compiled assets, credentials, private content or production configuration. |
| Production boundaries | PASS. No deployment, no old backend or host/data alteration. |

**Status: experimental, local candidate tested; not production-ready.** Unexecuted:
approved target Stack LTS24.71/GHC9.10.3, Haskell formatter check, full integrated
frontend persistence, real authenticated HTTP workflows, backup/restore and actual
device tests. Remote new run requires readback. The remaining mandatory quality
gates cannot be treated as passed. Next cycle: target Stack/formatter build and
separate mechanical change, then least-privilege storage/lab and authenticated
archive HTTP vertical slice. No public release.
