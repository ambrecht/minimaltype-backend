## ALPHA-01 · Retained archive portability (REL-EXIT-02)

Additive `GET /export/snapshot` route for a verified owner with retained
originals. Reuses the existing JSON snapshot-page schema and bounded immutable
manifest. `ExportOwnArchive` does not require active cloud_sync; `/sync/snapshot`,
`/sync/pull` and archive writes still do. Page/resume tokens convey no authority.
The previously planned NDJSON `/export` interface remains unavailable. No
migration, retention policy change or public deployment.

## ALPHA-01 — Hosted internal identity extension

Separately composed owner-only passkey BFF trust boundary, hashed ceremony
state and single-use offline enrollment, scoped hosted session provenance
and logout. Existing public v1 schema unchanged. See
[hosted alpha contract](docs/alpha-hosted-identity.md); smaller hosted archive
and snapshot byte budgets are transport-specific.

## 1.0.0-review.1 — P0 session lifetime clarification, 29.12.2026

No schema, path, status or DTO change. `login-token.expiresAt` is the effective
fixed 168-hour deadline for newly issued P0 credentials. No touch, refresh or
sliding extension. Earlier server revocation/401 takes precedence; reauthenticate
explicitly, pause only Cloud operations and preserve local archive/outbox.
Delivery failure consumes the already-committed admission budget; do not
automatically request more links. Production BFF remains unintegrated.

# 1.0.0-review.1 — 29.12.2026

Initial joint review: separate local numeric and global UUID identities; validated exact byte receipts and independent original read; account echo/precondition; shared Unicode limit and historic nullable start; P0 archive+pull+snapshot and explicitly staged P1/P2 interface proposals. New code is isolated contract/probe, not deployed or integrated. Further additive response changes require producer/reader compatibility tests; strict request schema versions. No existing repository or database changed by this contract work.
