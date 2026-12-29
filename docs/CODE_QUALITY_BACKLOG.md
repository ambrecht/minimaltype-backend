# Genesis — Code Quality Audit and Refactoring Backlog

**Audit base:** `1a06707520e606111728b36d3a4f12ddc931b0ef` (29 December 2026).
**Binding standard:** [Code Quality & Evolution Guide](CODE_QUALITY_GUIDE.md) v1.0, Git blob
`d93784b726c425641fca1ba4f88ad70fbe5163ad`. Read in full before this cycle.
This audit describes the actual source tree, not a production deployment.

## Scope and method

Inspected the full versioned foundation source, both TypeScript adapter probes, all four
migrations and the review schema, tests, build configuration, CI, contract JSON schemas and
the application entry point. Classified confirmed behavior, reproduced defects, static
observations and missing implementation separately. No production service, private text or existing account is used as a fixture. The existing frontend compatibility probe runs only against an authorized local source checkout and synthetic fixtures. The original source
tree includes only a loopback health API; the new adapter checks remain pure probes.

### Verified strengths to preserve

- `Writing.Domain` keeps original bytes, Unicode size and SHA-256 independent of projection.
- `Writing.PostgreSQL.archiveSession` separates named workflow steps but commits them in one transaction.
- `Identity.Context` exposes no unchecked account constructor. Runtime identity and database permissions remain distinct.
- `Entitlements.Policy` separates read/export of retained originals from paid write/sync.
- Search indexing is queued atomically but projected separately in bounded chunks (migration 002).
- `archive_seq` is permanent identity metadata (migration 004); no retention compaction enabled.
- Auth revocation and write coordination share the owner lock; shared reads and real expiry clock tested.
- Synthetic PostgreSQL role, Unicode, duplicate, rollback, concurrent archive and search retry checks exist.

### Findings and disposition

| ID | Priority | Area / guide | Current evidence and deviation | Acceptance / next action | Status |
| --- | --- | --- | --- | --- | --- |
| CQ-001 | P0 | §7, §10, receipt adapter | Reproduced: number/array change sequence accepted through regex coercion, malformed metadata reaches DTO or throws unrelated TypeError, invalid lifecycle fields accepted; malformed mapping UUID array accepted. `receipt.ts` had a 414-character conditional and untyped network trust. | Network values unknown until validated; separate local identity, receipt, exact GET, lifecycle and DTO steps; tests reject invalid fields without touching original. | Corrected in this cycle; not integrated into frontend. |
| CQ-002 | P0 | §7, §10, sync adapter | Reproduced: malformed change kind, session UUID and numeric resource revision reached durable callback; invalid cursor type and length accepted; unknown fields passed through. | Validate page/changes, canonical decimals, cursor and UUID, then enforce account/epoch/frozen window and contiguity; apply only supported fields. | Corrected in this cycle; actual IndexedDB integration still open. |
| CQ-003 | P0 | §§6.3, 13.3, 15, CI | Actual push workflow run 52546616990 failed before tests: relocated ghc-pkg could not load libnuma.so.1. Script also used python alias not guaranteed in clean Debian. | Export extracted library path before recache; explicit python3; repeat native lab locally and verify new CI result, not claim old run passed. | Closed: exact commit 5bdcb0d, GitHub Actions run 52549553551 both jobs passed. |
| CQ-004 | P0 | §§6.3, 13.3, 15, build | Target Stack LTS24.71/GHC9.10.3 pinned but not actually built; fresh lab uses GHC9.6.6; no pinned Haskell formatter or format gate. | Build/test approved Stack in clean isolated environment; pin one Haskell formatter, format mechanically in a separate commit and enforce check in CI. | Closed on 8e61d41: GitHub Actions run 52552111141 all three jobs pass, GHC 9.10.3/PG17.12 actual 30 examples. New changes require rerun. |
| CQ-005 | P0 | §§8, 11, privileges | `003_identity_capability.sql` functions created by disposable cluster superuser; production least-privilege SECURITY DEFINER ownership not yet modeled/verified. Auth role can insert tokens and update last_seen; dedicated issuance policy absent. | Add versioned least-privilege owner/grant design and actual role-denial/function-ownership tests; establish identity creation/revocation/expiry end-to-end. | CQ-005A verified on 4eb290d: all 3 CI jobs run 52557506419 passed, including target GHC/PG role probes. BE-D01 exact cd852a9, all 3 CI jobs 52562305763 pass: stored challenge, atomic issuance, role narrowing, concurrent redemption and 23-table recovery. BE-D02 exact 635deeb, all 3 CI jobs 52571232414 passed: bounded artifact cleanup, 44 tests and 23-table restore. BE-D03 exact 680fb1a, all 3 CI jobs 52582830376 pass verified private identity HTTP; BE-D03-T01 exact 6ea33ff, all 3 CI jobs 52585127746 pass, corrects reproduced 30-day versus effective 7-day deadline and delivery-failure budget. BE-E01 adds verified effective session detail lookup; provider/BFF and release remain gates. |
| CQ-006 | P0 | §§8.4, 13, recoverability | `contracts/schema-review/001_core_schema.review.sql` and `migrations/001_core.review.sql` are exact duplicate SHA-256 2e88aa2b153529baba7f83d817277e5c73c61f69c0cb53264def274ebbe6b7c9. Migration comment says not executed although executed in native lab. No exercised backup/restore or production migration runner. | Canonical SHA-256 manifest/ordered lab ledger; tested interrupted migration rollback and fail-closed replay; new-cluster custom backup, role and original restore verified locally including truncated dump denial. | CQ-006 verified: exact 139ec20, all three CI jobs 52560161083 passed; real deployment migration/operational recovery separately gated. |
| CQ-007 | P0 | §§6, 8, 10–11, HTTP | `app/Main.hs` serves only health; BE-D03 tests private identity transport via separate synthetic binary, but no authenticated private archive/account routes, bounded request/connection pressure, sanitized SQL failure mapping, login/refresh or CORS/CSRF boundary. | Isolated real HTTP POST archive and GET exact original; missing/expired/revoked/foreign, replay, mismatch, size, rollback and error contract tested before integration. Distinguish readiness from liveness. | BE-E01 exact 5dcfe99 all 3 CI 52587405497 pass; BE-E02 adds bounded HTTP/response admission, independent delivery, reconnectable slots, timeout/readiness/shutdown and OpenAPI audit; exact BE-E02 target pending, production BFF/operational release remain open. |
| CQ-008 | P0 | §§7–10, sync domain | `Sync.Domain.Change` holds only sequence + session; `Sync.PostgreSQL.pullWindow` lacks kind/revision, epoch, signed cursor and snapshot/retention. | Implement owner/epoch/highWater scoped signed or stored opaque tokens, typed changes, bounded pages, proven complete snapshot; no compaction before proof. | BE-F01 typed delta and signed cursor; BE-F02 bounded snapshot and recovery implemented in isolated lab. Exact CI, retention/compaction and actual frontend integration remain gates. |
| CQ-009 | P0 | §§7, 9, portability | Probe promises local/cloud ID mapping & atomic callback; no actual durable account-scoped mapping/outbox/records+cursor transaction in this repo. | Integrate separate cloud adapter without WRITE dependency; test crash/retry, account switch, delayed response, exact portable import/export, two real synthetic accounts. | BE-F03 isolated browser persistence and actual HTTP integration verified locally; MVP-0 actual frontend, lifecycle and durable portable lineage still open. |
| CQ-010 | P1 | §§4–6, source readability | Parent `Core.Error` 303-char declaration; `Core.Types`, `Identity.Context`, `Entitlements.Policy`, `DB.Transaction`, `Sync.Domain/PostgreSQL`, `Writing.Domain/Contract.V1`, `HTTP.Json` use abbreviated names, densely packed declarations, mixed checks and positional records. | Mechanical formatter-only commit followed by named validation/DTO, identity/capability and sync workflows. | Runtime refactor verified on 4eb290d; strict target CI 52557506419 passed. Test fixture readability remains CQ-013. |
| CQ-011 | P1 | §§4, 8, SQL structure | Long parameterized SQL across `Writing.PostgreSQL`, `Search.PostgreSQL`, identity and transaction; transaction boundaries are explicit, but large tuple decoding and abbreviations hamper review. | Runtime statements reflowed at their named call sites; owner lock and bindings unchanged; all 26 SQL statements token-compared. | Runtime reflow verified on 4eb290d with target CI 52557506419; row decoding and fixture SQL further improve when affected. |
| CQ-012 | P1 | §§6, 8.3, Search | Named search steps and bounded durable retries already exist; `claimNextPendingJob` uses generic fail for impossible row count; SQL errors classified coarsely, no supervised worker or search coverage contract. | Typed storage classifications; tested worker lifecycle, cancellation, unavailability, rebuild, lag reporting; never block archive. | Open. |
| CQ-013 | P1 | §§4, 13, test quality | `test/Main.hs` 260 lines, 87 >100 chars; fixtures reset per example and 2 property checks exist, but business fixtures/helpers/testing layers crowded; limited properties beyond text/chunks. | Split domain/contract/DB/concurrency suites, preserve actual test count; isolated fixtures, lost-response-after-commit, lock timeout/deadlock, backup/restore and sync properties, negative identity compile probe. | SyncSpec separated in BE-F01; remaining domain/DB groups open. |
| CQ-014 | P1 | §§4.1, 7, tooling | Adapter files initially had compact style, now explicit named steps; no checked-in strict adapter tsconfig or pinned Prettier in parent. | Standalone strict tsc config; reproducible Node tests; pin a formatter and type-check/format CI; retain separate consume-probe. | Closed: strict TypeScript and Prettier pinned; both local and CI run 52549553551 passed. |
| CQ-015 | P1 | §§4, 5, 16, documentation | `Infrastructure.DB.Archive` compatibility re-export only; review/contract docs contain historical language. Larger modules lack consistent ADRs and dependency declarations. | Keep re-export until usage audited; update source docs and ADRs with actual decisions, contracts and migration/recovery semantics. No broad rearrangement. | README current status normalized in BE-E02; historical reports retained. |
| CQ-016 | P1 | §§8, 10, future metadata/refine | DB checks metadata tag count, not per-tag max length; REFINE table exists, no validated route and no full lifecycle/revision operation. | Define validated metadata domain and revision rules; new additive constraint migration with nonempty upgrade, exact original retained. | Read validation in BE-E01 rejects invalid tags/metadata version; metadata write and constraint migration remain open before feature enablement. |
| CQ-017 | P2 | §§12, 14, operations | LIVE/Billing/snapshot infrastructure not implemented; no service response capacity, pool, actual backup/restore latency profile. | Only after secure core, establish independent LIVE lifecycle, bounded fanout/replay, entitlement and measured performance; no public stream or charges before approval. | Not implemented, deferred. |

### Quantitative readability scan (base only, not a quality score)

| Source area | Files | Lines | Lines > 100 characters | Longest line |
| --- | ---: | ---: | ---: | ---: |
| Haskell library | 13 | 641 | 36 | 427 |
| Haskell app | 1 | 14 | 1 | 106 |
| Haskell tests | 1 | 260 | 87 | 293 |
| TypeScript probe | 2 | 55 | 22 | 414 |
| SQL migrations | 4 | 218 | 47 | 249 |

Long query literals and generated data may be justified exceptions; these counts do not
prove defects. The findings above identify actual functional and architectural risks.

## Sequencing

1. Close CQ-001/002 boundary defects; restore CI CQ-003; retain synthetic baseline.
2. CQ-004 reproducible target build and formatter gates, separate formatting-only commit.
3. CQ-005/006 secure least-privilege migration/restore foundations.
4. BE-D01 verified challenge/issuance (isolated); BE-D02 bounded identity artifact lifecycle; BE-D03 isolated private identity HTTP and scanner-safe test bridge; BE-D03-T01 fixed effective deadline; BE-E01 authenticated private account/archive HTTP slice CI-verified; BE-E02 bounded resource/reliability hardening before delta cursor, production BFF separately gated, no publicly hosted endpoint.
5. CQ-008/009 actual cursor and durable frontend integration.
6. Incremental readability module passes CQ-010–016, prioritized by modified module or risk. HTTP test scenarios separated; Hspec suite modularization remains CQ-013.
7. CQ-017 only after separate authorization and core acceptance.

The guide remains unchanged. This is a risk-ranked engineering backlog, not a
claim that every proposed product capability must be implemented at once.
