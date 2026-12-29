# BE-D02 — Bounded expired login artifact maintenance

**Base:** `cd852a931d7fae6fffa28ff62040a9823272a58d`.
The exact BE-D01 [CI run 52562305763](https://github.com/ambrecht/minimaltype-backend/actions/runs/52562305763)
passed all three jobs, including 43 examples, 300 generated property cases and
23-table fresh-cluster recovery on the pinned target stack.

**Exact target verification:** [CI 52571232414](https://github.com/ambrecht/minimaltype-backend/actions/runs/52571232414) passed all three jobs for 635deebbadf36ebb8f49b22ab439fc4a7f1e3683. Target GHC 9.10.3: 44 examples, 300 properties, 23-table restore and actual role probes.

**Scope:** isolated database capability for expired login challenges and dormant
rate-limit keys. This capability is not scheduled or enabled in a hosted service.
No access-token, identity, account, manuscript, metadata or receipt deletion.

## Problem and decision

D01 creates challenge and pseudonymous rate-limit records but has no bounded
retention operation. Unlimited accumulation is a resource and privacy risk.
A synchronous cleanup in every login would put secondary work in that path.
A general-purpose deletion framework or new background service is unwarranted.

Add one versioned migration and one explicitly callable, bounded maintenance
function. The function can delete at most 128 old challenges and 128 old rate
keys per invocation. Candidate rows are chosen by indexed expiry/age and key
order, locked with SKIP LOCKED, and rechecked against a single server-clock
cutoff before deletion. Locked rows are left for a later invocation. A fixed
one-hour grace after challenge expiry and 24 hours after rate-window start are
conservative **synthetic laboratory parameters**, not an approved production
retention policy. A caller cannot supply a cutoff or cap.

Only an independent maintenance capability can invoke the function. Its separate
NOLOGIN, NOBYPASSRLS, NOINHERIT definer may read the relevant keys/time columns
and delete only the two artifact tables. Row locks need a narrowly scoped UPDATE
column grant to the function owner; no login/role membership is granted to that
owner. The callable runtime has no direct table authority, no authentication
capability and no role membership in the function owner. Neither the definer
nor the caller has manuscript or session-token deletion authority. Fixed
search_path, no PUBLIC EXECUTE. The function returns only two row counts.

There is no production job, retention change or service configuration in this
package; any real execution, retention policy, operational frequency and
production migration require separate review and explicit release approval.
No cleanup of revoked/expired access tokens until the re-authentication and
replay/rotation contract is settled. Skipping locks makes the workload bounded
in modified rows, not a proof of maximum scan time, table-lock latency,
storage retention or infrastructure capacity. Measure actual load before
choosing a maintenance cadence.

## Actual verification

- The prior migration left no cleanup capability. Added migration 007; first six
  migrations and contract files are unchanged. In a real nonempty disposable
  upgrade, an existing synthetic challenge and rate key, timestamps, state and
  count were preserved. The migration itself executes no deletion.
- Hspec seeds 130 sufficiently old records in each artifact table, plus a
  recently expired challenge, recent dormant rate key, actual active challenge
  and active rate-limit buckets. An independent real PostgreSQL transaction
  holds locks on one old challenge and one key. Maintenance through another
  actual connection returns (128,128), then (1,1) under the held locks within
  3-second test timeouts; after lock release (1,1), then (0,0).
- Active challenge remains redeemable; previously consumed address allowance
  remains enforced (four additional admissions, sixth denied). Authenticated
  account and existing retained original remain accessible and byte-exact.
- Role probe verifies ownership, no superuser/BYPASSRLS, no caller raw select
  or delete, no foreign runtime execution, no PUBLIC execute or schema CREATE.
  Actual attempts to delete access tokens and original texts as the cleanup
  definer fail; maintenance cannot authenticate or directly delete challenges.
  Actual controlled function is called with one seeded candidate in each table
  inside rollback transaction before and after fresh-cluster recovery.
- `scripts/run-native-lab.sh --randomize --seed 731711` and
  `--randomize --seed 148222`: 44 Hspec examples, 0 failures, 300 generated
  property cases and 1 selected recovery-seed example per run. Actual PostgreSQL
  17.12, native GHC 9.6.6; 7 migration files, migration drift and interrupted
  rollback tests, 23-table fresh-cluster backup/restore, schema/ACL/role match,
  new maintenance role and actual owner-only original receipt checks, malformed
  backup rejected, health verified. No production data.
- Strict native `scripts/check-source.sh`: initially reported a test name
  shadowing Hspec's context; renamed to authenticatedContext. Final strict
  compiler and forbidden AccountContext construct probe pass. Ormolu 0.7.2.0,
  shell syntax and 9 schema tests pass.
- Exact target GHC 9.10.3/Stack LTS24.71 CI passed on the commit above.
  No HTTP tests or real delivery provider were run in this package.

## Primary sources actually consulted

[PostgreSQL 17 SELECT](https://www.postgresql.org/docs/17/sql-select.html):
row-lock skipping for competing workers.
[PostgreSQL 17 CREATE FUNCTION](https://www.postgresql.org/docs/17/sql-createfunction.html):
definer privilege and trusted search path semantics.

## Code Quality Guide §18

| Criterion | Evidence/status |
| --- | --- |
| Current source and contract | Exact BE-D01 source/candidate manifest and auth contract, guide read. |
| Concrete scope | Bounded retention only; no speculative job architecture. |
| Names/format/types | Explicit challenge/key cutoffs, named query phases, scalar counts; formatter and strict compile. |
| Abstractions | One SQL capability; no framework or dependency. |
| Module boundaries | Auth/WRITE token and original paths unchanged; maintenance isolated. |
| Original integrity/isolation | Actual retained original, active login and rate budget preserved; roles verified. |
| Errors and effects | No caller-supplied scope; transactional deletion, locked candidates deferred. |
| API/migration | HTTP contract unchanged; additive 007, nonempty upgrade passes; no actual retention activation. |
| Executed gates | Local native, role, restore, schema, compile and format pass; exact target CI passed. |
| Privacy/security/regression | Synthetic data only, no mutation of accounts or manuscripts; actual denial probes. |
| Risks/limits | No scheduling, load evidence, production retention approval, provider or access-token rotation. |
| Documentation | Historical FOUNDATION labeled, prior exact CI and backlog updated. |
| Review | Scoped migration, fixture/test, lab runner/restore and docs; no secrets or production configuration. |
| Production | Unchanged; no costs or hosting. |

Next BE-D03: isolated scanner-safe identity transport. Test repeated GET/HEAD
against the confirmation page before explicit same-origin POST; no challenge
consumption, account or session creation on navigation. Explicit confirmation
works once. Synthetic mail capture only; generic response, strict body limit and
origin/CSRF checks. Then private archive HTTP vertical slice CQ-007.
