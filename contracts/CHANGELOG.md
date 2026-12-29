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
