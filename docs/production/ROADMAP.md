# Prioritized roadmap

Phase 0 — baseline: inspect exact refs and reviews, restore-lab integration retained, exact isolated CI, risk register, evidence and status. Finish only after actual CI conclusions and independent review, then one bounded P0 at a time; branch `genesis/production-readiness`. No release automatically.

| Sequence (user phases) | Work and risk IDs | Exit evidence |
| --- | --- | --- |
| 1 — private alpha | OPS-06, REL-14, TRUST-02 | legitimate read-only exact host baseline; synthetic matching BFF/HTTPS backend acceptance when possible; actual host and physical owner separately approved. In parallel isolated independent work while host blocked. |
| 2 — identity | ID-01, TRUST-02, RATE-04, SESSION-05 | ADR and negative test design first, additive isolated new multi-owner identity preserving Alpha; scoped ceremonies and per-tenant enrollment/revocation/expiry/recovery. |
| 3 — tenant security | TENANT-03, SEC-13 | executable ≥100-account role/HTTP matrix and regressions, zero cross-owner successes; no privilege widening. Start testing existing boundary even before multi-user public auth, distinguishing lab authority from real auth. |
| 4 — concurrency | POOL-07, PERF-16 | bounded role-specific pool/library compatibility and capacity budget, readiness semantics, checkout context/release/cancel/rollback; isolated fault/load tests. |
| 5–6 — integrity and sync | DATA-08, SYNC-09, EXIT-10 | exact original/receipt/rollback fault matrix, full multidevice/auth/IDB and retained export >50k, no truncated pages. |
| 7 — lifecycle | LIFE-12, SESSION-05, DR-11 | synthetic full lifecycle including deletion (approval for actual policies), retained export, revoked identities, backup handling. |
| 8–10 — commercial/search/live | BILL-17, SEARCH-18, LIVE-19 | mock payment events, bounded worker, consented owner channels; no paid or public release yet. |
| 11 — security | SEC-13, TRUST-02, RATE-04 | exact scans, SBOM, provenance and systematic isolated protocol/security acceptance. |
| 12–13 — monitoring/recovery | OBS-15, DR-11 | privacy-safe metrics and test alerts, encrypted independent synthetic complete restore plus RPO/RTO measurements. |
| 14–15 — performance/reliability | PERF-16, POOL-07, DATA-08, OPT-21 | measured ramp and fault injection, capacity plan and 24h soak; no load on shared host. |
| 16–18 — release/handbook | REL-14, DOC-20, all P0/P1 | complete exact pipeline incl staging smoke and rollback with approval boundaries, full handbook + independently reproducible acceptance report/PDF/ZIP. |

**Next highest actionable isolated P0 recommendation:** TENANT-03 first regression baseline against existing two-role verified boundary, not loosening Alpha authentication. Build explicit 100-account negative test harness using real disposable PostgreSQL restricted roles, verify same identifiers/account context and exact positive reads, invalid/foreign owner, receipt and rollback/reuse. This tests central invariant before modifying identity/pool. In parallel design TRUST-02/ID-01 (review-only ADR and phase 2 protocol); require synthetic regression before enabling any new API. Actual host gate remains independently BLOCKED until access/approval. Every cycle logs exact SHA, actual commands/results, known failures, rollback and next work.

**After phase zero:** ordinary isolated TENANT-03 exact test-only candidate 744b341616d2e01154d99db00eb1fe4e3d095a4c passed 100 distinct synthetic owners, positive live donors and 900 cross-scope + 300 protocol/conflict negatives on native+target; not public auth or load acceptance. ID-01/TRUST-02 ADR and disabled additive migration012 storage-only local and exact e8a6d4c full CI PASS at storage-only scope, recorded in progress/test matrix. Follow with migration013 preauthorized initial verified-result onboarding definer transitions (no public HTTP/runtime), then 014 discoverable authentication/CAS/provenance before new runtime wiring.

**After storage-only acceptance:** migration013 isolated preauthorized onboarding transitions (local strengthened actual SQL/race/lock tests PASS, exact CI pending). Before issuing discoverable auth/runtime, prioritize NS-23 migration014: production markers denied by ordinary lookup/context/revoke, legitimate ordinary/Alpha behavior preserved, production marker+active credential/account and no ambiguity, separate NOLOGIN context/API role and tests. Migration015 then discoverable auth challenge/lookup/CAS/BE and actual verifier integration separately. No public auth completion claimed.
