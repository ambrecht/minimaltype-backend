# REL-EXIT-02 — Retained originals after expiry

Baseline: `6f976d34cbf793c0a1ced7db51566b9d7520cef6`. The previous
frontend export is verified (Alpha source candidate `84778c73`), but
`/sync/snapshot` requires `SynchronizeDevices`. This contradicts an already
defined backend capability for ownership: `ExportOwnArchive` is permitted
regardless of paid entitlement while the original is retained.

## Decision and scope

Expose a separate `GET /api/v1/export/snapshot` endpoint using the existing
snapshot DTO, manifest, owner/epoch checks, checksum verification, pagination,
budgets and admission. Its only capability is `ExportOwnArchive`. No new DB
role, migration, original write, subscription, deletion, or retention policy.
Transient manifest storage is the existing bounded exception to read-only
original access. Explicit sync and archive writes remain gated. The planned
NDJSON `/export` operation remains planned, not repurposed. A snapshot page
token can identify the same owner-scoped manifest, not grant any other access.

The Nginx candidate allows only the exact additional GET path. The frontend
BFF must explicitly allow the new route and switch its intentional download
to it; local WRITE is not changed. These candidates require coordinated
private Alpha approval, not automatic deployment.

## Tests and Code Quality Guide

Read guide, AGENTS, current exact source, reviewed OpenAPI, auth and sync
contracts. The small capability-specific wrappers share the existing verified
transaction and the HTTP parser. No generic repository or schema change.
Regression tests cover an empty never-entitled export, complete multi-page
retained originals including current trash metadata and original checksums
after expiry, wrong account, missing credential, foreign continuation,
invalid query, refusal of paid sync/POST, original count unchanged, and
existing oversized snapshot/retention guarantees. Separate hosted test
exercises the service/owner boundaries, actual hosted response byte budget
and continued refusal of upload/sync with expired cloud access. OpenAPI
audit covers the additive operation and still refuses all planned routes.
No real user or data, no production changes.

Execution and exact CI evidence must be verified before this work package
is considered complete. Hosted deployment, actual owner backup/recovery,
physical devices, and a retention/deletion decision remain independent gates.

Local evidence on Debian 13 / x86-64, pinned GHC 9.6.6 and PostgreSQL
17.12: the unchanged baseline with the new regression reproduced HTTP 404
for the authenticated never-entitled export. The candidate then passed the
full native lab: 52 Hspec examples, 400 property cases, real 9-operation
OpenAPI HTTP audit (17 planned operations refused), complete expired-owner
multi-page original export, hosted expired-owner export and 27-table
backup/restore. Ormolu 0.7.2.0, strict source checks, 9 schema tests and
`git diff --check` passed. A final signatures-only readability reflow was
checked by the formatter and compiler. Target GHC 9.10.3, packaged runtime CI
and browser integration are still to be verified on the exact candidate.

Hosted harness rerun with the additional revoked-token export check also passed.
