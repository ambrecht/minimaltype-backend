# Performance baseline — 027 fixed-budget isolated HTTP workload

Status: **PASS (hardened local synthetic candidate only)**; exact clean remote full repeat and four CI pending. No production capacity/SLO gate.

Base `f0468d6af35cbb87906c3635888d88564dd08b7d`, tested source/test patch SHA256 `02cbb627f8aa3f6b588b4c2c8fb7cb3657eb4e3f9cc0eb0dbea02995ffb45f17`. [Complete machine-readable measured evidence](evidence/workload-027-native-candidate.json) (18 primary and separately measured recovery phases, exact per-class latency p50/p95/p99/count/rates, admission/WAI/role/RSS, actual faults and environment). [Method ADR-003](ADR-003-ISOLATED-HTTP-WORKLOAD.md).

## Actual environment

- ghc 9.6.6, RTS capabilities 1; PostgreSQL 17.12 (Debian 17.12-0+deb13u1); Python 3.12.16. Linux x86_64, AMD EPYC 7763 64-Core Processor, 9 visible processors, CPU affinity `0-8`, 10206448 kB visible memory. cgroup CPU/RAM limits unavailable (null).
- Actual lab database max_connections=100, shared_buffers=128MB, work_mem=4MB; tested application budget12 incl work 2/1/1 + probe3 + ops reserve3, response admission2. Not actual hosted DB configuration.
- Clients preconnected, synchronized event; measured latency per attempt until full response body consumed, validation/connect outside primary measurement. Recovery reconnect/validation/backoff included separately. Sample DB role counts and Haskell RSS with ≥20ms delay between query samples (lower bound).

## Results

- Primary **570 offered / 22 success / 548 HTTP503**, zero transport or other errors. Actual admission 540 acquired, 30 direct refused; **518 post-admission 503**. That residual is not measured by per-role cause yet. Do not equate all 503 with socket/outer-admission refusal.
- Recovery: 548 logical operations, 548 explicit bounded serial attempts, 548 success, 0 HTTP503; zero unexpected/transport. All intended writes/reads/sync completed after explicit recovery; no hidden automatic retry.
- Measured peak primary client in-flight 84, WAI in-flight 3, exact admission peak 2. Sampled role PID peaks archive/bearer/entry [3, 2, 1], work-lease peaks [1, 1, 0], Haskell process VmRSS peak observed 58444 KiB. No claim of 100 simultaneous successful/admitted requests or remote DB process peak.

| Offered distinct authors per operation | Archive success / 503 | Read success / 503 | Sync success / 503 |
|---:|---:|---:|---:|
| 1 | 1 / 0 | 1 / 0 | 1 / 0 |
| 4 | 1 / 3 | 1 / 3 | 1 / 3 |
| 10 | 1 / 9 | 1 / 9 | 1 / 9 |
| 25 | 1 / 24 | 2 / 23 | 1 / 24 |
| 50 | 1 / 49 | 1 / 49 | 1 / 49 |
| 100 | 2 / 98 | 2 / 98 | 2 / 98 |

### 100 offered stage (each operation separately)

| Operation | Actual peak client / WAI | Admitted / direct refused | Success / 503 | Success latency p50 / p95 / p99 ms (N) | 503 p50 / p95 / p99 ms (N) | Offered / success per second |
|---|---:|---:|---:|---|---|---|
| archive | 84 / 3 | 99 / 1 | 2 / 98 | 15.716 / 43.141 / 43.141 (2) | 19.206 / 33.866 / 36.094 (98) | 2066.209 / 41.324 |
| read | 56 / 3 | 86 / 14 | 2 / 98 | 18.588 / 42.046 / 42.046 (2) | 11.967 / 30.078 / 32.619 (98) | 1994.588 / 39.892 |
| sync | 66 / 3 | 99 / 1 | 2 / 98 | 10.602 / 41.243 / 41.243 (2) | 12.41 / 25.346 / 33.735 (98) | 2290.256 / 45.805 |

Nearest rank percentiles with actual N. A p95 from 2 successful attempts is descriptive, not a statistically established percentile/SLA. Full JSON includes all phases, all outcome classes and recovery rates.

## Fault and integrity evidence

- Actual lock_timeout: target HTTP503 after 1006.574 ms, concurrent independent neighbor HTTP200 and readiness HTTP200. Observed exact synthetic blocked PID/holder; actual lock deadline or separate exact termination, no partially persisted original/state/receipt/change, explicit same-ID retry201 and replay200.
- Actual terminated_blocked_connection: target HTTP503 after 27.745 ms, concurrent independent neighbor HTTP200 and readiness HTTP200. Observed exact synthetic blocked PID/holder; actual lock deadline or separate exact termination, no partially persisted original/state/receipt/change, explicit same-ID retry201 and replay200.
- 100 actual distinct-owner HTTP404 refusals, 200 verified live positive donor reads before/after. New disjoint fixture range preflight 0 of each table; all 100 independent owner counts and byte/SHA-256/receipt/change/initial state exact. 190 ramp +2 fault =192 each of original/state/receipt/change, no other row; retained prior fingerprints unchanged and role backends closed.
- Initial measurement candidate had fixture-ID overlap with prior entry test 240001, failed global193 vs192 after per-owner checks. Corrected disjoint 260xxx range and state checks; above is corrected full candidate exit0, no count weakening.

## Recommendation (not accepted production configuration)
The small fail-fast role composition rejects almost all 100-offered burst demands despite eventual explicit recovery. Do not tune a real host or raise connection budgets from this local sample. First instrument aggregate per-role Busy/Unavailable/other 503 cause and compare a bounded short FIFO bearer wait (same physical budget, no readiness competition) under repeated same-data read/account traffic; quantify uncertainty and preserve explicit idempotent retry/no-writes/tenant isolation. Only then consider broader measured throughput, bounded queue/fairness and actual authorized host/soak/SLO gates.

## Exact corrected source and independent runs

Exact remote `5fe7a2068e61c759b9628aa6fceed7d9f1fc27cd` passed the clean pinned local full suite and all four remote jobs. The previous `62cae76` target GHC9.10.3 failed only test-local shadowing at lines112/117/121; exact correction renamed that binder, no test/runtime semantics changed. See [run53117465397](https://github.com/ambrecht/minimaltype-backend/actions/runs/53117465397), [packaged53117465444](https://github.com/ambrecht/minimaltype-backend/actions/runs/53117465444) and artifact18392583874 (expires 2027-01-08 09:20 UTC); native and target each verified 20/0 and independent 192 each original/state/receipt/change. Full aggregate exact per-phase files: [local](evidence/workload-027-exact-local.json), [native CI](evidence/workload-027-native-ci.json), [target CI](evidence/workload-027-target-ci.json).

| Actual run | Primary success / 503 (570 offered each) | Direct outer refusal / post-admission 503 | Explicit recovery success / attempts | 100-offered archive/read/sync success |
|---|---:|---:|---:|---:|
| exact local9.6.6 | 24 / 546 | 70 / 476 | 546 / 546 | 2 / 1 / 2 |
| exact native CI9.6.6 | 20 / 550 | 88 / 462 | 550 / 550 | 2 / 1 / 2 |
| exact target CI9.10.3 | 29 / 541 | 112 / 429 | 541 / 541 | 2 / 4 / 4 |

Zero primary transport errors/unexpected responses. All explicit serial recoveries first attempt; not a concurrent throughput result. At100 offered, exact target actual client peaks93/62/67, not 100 admitted or simultaneously served. Fault target HTTP503 local1009.846/41.744ms, native1004.085/24.470ms, target1004.590/24.371ms with observed exact synthetic lock/termination, independent neighbor/readiness200, exact no partial rows and explicit retry201/replay200. Measurements vary materially with scheduling and runner; successful latency sample counts remain small. No inferred post-admission cause until separate aggregate role instrumentation. No production cap, SLO, or live host acceptance.
