# Production acceptance gates

Statuses exactly PASS / FAIL / BLOCKED / NOT TESTED. PASS requires test date, exact tested source SHA, environment, commands/references, concrete result, reproducible artifact/log. FAIL below means a specific incompatible requirement observed in source or executed test; not a claim of penetration success. BLOCKED means required legitimate external access/decision unavailable; NOT TESTED means a required gate not yet executed at scope. Scoped synthetic passes remain separate, not promotions of incomplete production gates.

| Gate / related risks | Status | Acceptance condition / current reason |
| --- | --- | --- |
| Original integrity / DATA-08, EXIT-10 | NOT TESTED | 100% verified independent original bytes across agreed corpus, faults and export; partial native proof strong, >50k export absent. |
| Cross-tenant / TENANT-03 | NOT TESTED | ≥100 distinct synthetic owners, zero unauthorized success; current tests use smaller multi-owner fixtures. |
| Identity & WebAuthn / ID-01, TRUST-02, RATE-04, SESSION-05 | FAIL | explicit singleton Alpha owner/credential is incompatible with required multi-account auth/recovery; existing hosted test is synthetic owner. Production identity/attestation and 100 tenants plus actual BFF/physical devices. |
| Account lifecycle / LIFE-12 | FAIL | full deletion/add/recovery/session-management absent by code; production policies and synthetic tests required, no real deletion. |
| Multi-device sync & offline recovery / SYNC-09 | NOT TESTED | three independent profiles, local WRITE unaffected, independent reads and account-switch/resume. |
| Complete retained archive export / EXIT-10 | FAIL | executed 50,105-session archive refusal; no loss but completeness requirement not met; complete bounded paginated exit and original hash equality. |
| Concurrency/service capacity / POOL-07, PERF-16 | NOT TESTED | at least 100 concurrent distinct active test users with bounded admission and no leak, defined workload. |
| API performance / PERF-16 | NOT TESTED | P95 <250ms ordinary operations under documented representative workload; measure p50/p95/p99/error/resource. Target revisited only by evidence; no measured values yet. |
| Security / SEC-13, TRUST-02, RATE-04 | NOT TESTED | zero unresolved critical/high confirmed findings, comprehensive isolated protocol/tenant/security/supply-chain checks, redacted reports. |
| Observability / OBS-15 | FAIL | source health/readiness with bounded logs, no demonstrated access-controlled metrics/alert pathway. Alarm drills and privacy review. |
| Availability / OBS-15, PERF-16 | NOT TESTED | 99.9% monthly SLO hypothesis, proven monthly observation not inferred; isolated defined measurement + actual authorized monitoring. |
| Disaster recovery / DR-11 | BLOCKED | independent encrypted offsite storage/key management and whole-host recovery not proven; synthetic independent restore can progress now; full operational key/storage decision needed. RPO ≤24h, RTO ≤2h, 100% original integrity measured. |
| Full restore / DR-11 | NOT TESTED | prior and fresh native 27-table isolated restore PASS at narrow scope; complete host loss/re-enrollment/roles/storage and integration not yet. |
| Migration tests / REL-14 | NOT TESTED | 11 checksum and native synthetic nonempty migrations PASS; full exact future candidate fresh/nonempty/failure/role restore still required. |
| 24-hour soak / PERF-16 | NOT TESTED | isolated ≥24h, faults and resources stable, unchanged byte hashes. |
| Pipeline/release / REL-14, DOC-20 | NOT TESTED | full mandatory production CI with security/tenant/browser/perf/package/rollback; exact source native/adapter/target/package pass, no full production pipeline or staging auth gate. |
| Deployment+rollback / OPS-06, REL-14 | BLOCKED | actual exact installed host/ingress/BFF and authorized smoke/rollback not proven; no production deployment authorized. |
| Billing / BILL-17 | NOT TESTED | mock verified signature/event lifecycle, no real payment activation. |
| Search & LIVE / SEARCH-18, LIVE-19 | FAIL | internal derived worker/no deployed worker/search API, no owner-safe LIVE implemented; feature acceptance and explicit release approval. |

Release is `NOT_READY` until all applicable gates pass on appropriate target and explicit permission granted. No percentages without a computed agreed denominator and all exact gate criteria. Current production acceptance count PASS 0 / FAIL 5 / BLOCKED 2 / NOT TESTED 12. Scoped synthetic results remain real evidence in [test matrix](TEST_MATRIX.md).
