# MVP-001-H — isolate and clean up synthetic instances

Base: `cfb8eff4a0b5b03ccd777cde2c3c5b8cd59265c0` (all three jobs in CI 52603335409 passed).
No business logic, database migrations, API contract, productive runtime, or production configuration changes.

## Reproduced on the original code

A real unrelated local HTTP server returned 200 and the original acceptance helper
entered the body before its own service started. Two concurrently started
initializers both approached the same state and one hit a directory creation race.
Two separate lab states sharing the fixed database port resulted in a failed
second bind. An initialized database remained running when a caller failed without
the explicit stop command. All reproduction states were synthetic, isolated, and stopped.

## Small operational correction

- Default developer ports remain HTTP 8788 and PostgreSQL 58718. Explicit
  `MT_MVP_HTTP_PORT` and `MT_MVP_DB_PORT` can select other distinct loopback ports,
  1024–65535. Test runner chooses a distinct ephemeral port pair; actual bind
  errors fail closed. No process belonging to another state is killed.
- A per-state lifecycle file lock serializes initialization, migration, serve and
  explicit stop. Owned state and database directory are checked before mutations.
- A stable 32-byte random per-lab discriminator is added atomically to the
  marked local state; existing valid states receive it on startup. It is not
  user authentication. The lab executable requires exactly one matching
  `X-MVP-Lab-Instance` on all requests, before entering the domain API, and
  echoes it in handled responses so readiness cannot accept a foreign server.
  It is an accidental-instance isolation guard, not a production security boundary.
- The lab owns its Haskell child and PostgreSQL lifecycle while serving;
  controlled exit, startup failure and SIGINT/SIGTERM clean up the owned
  database. Test finally blocks also stop the instance after failures.
  An operating-system crash or SIGKILL cannot run the shell cleanup;
  the explicit idempotent `stop-db` and process-death check remain recovery tools.
- `init` alone intentionally leaves its successfully initialized database
  available for local operator operations. `serve` stops it on exit.
- `scripts/mvp-lab.sh instance` returns the local discriminator to the operator
  wrapper. Never expose this output to a browser or external API. The private
  frontend wrapper checks the matching response header and uses the same ID
  for its server-only BFF. Test identities and passwords are not logged.

## Actual checks

Pinned Debian native GHC 9.6.6 and PostgreSQL 17.12. Ran:

- `scripts/check-source.sh`: strict compile and negative boundary probes passed.
- `scripts/check-haskell-format.sh check`: Ormolu 0.7.2.0 passed.
- `scripts/run-native-lab.sh --randomize --seed 731711`: 52 Hspec examples,
  400 property cases, real HTTP contracts, migration/backup/restore passed.
- `python3 contracts/contract-tests/test_schemas.py`: 9 passed.
- `python3 test/mvp-instance.py`: original archive/restart/receipt tests plus
  concurrent initialization, parallel isolated instances, foreign login
  rejected before synthetic delivery, occupied HTTP and database ports and
  explicit failed-test cleanup all passed. All generated states are synthetic.

Exact new commit target CI remains a separate verification. Frontend and physical
device acceptance are separate; no claim of external hosting capability.

## Quality Guide §18

Current source, guide, contracts and base CI reviewed. No domain semantics or
API schema changes; only local synthetic entrypoint/operational envelope.
Configuration validated, bounded failure paths, explicit lifecycles, no authority
bypass or sensitive payload logging. Reproduced failures and ran concrete
strict/format/native/schema/postgres integration tests. Diff contains no
private data or credentials. Existing Production, existing database, public
hosting, new services and billing remain untouched. Open: target CI on the
exact new commit and production-grade authentication/hosting gates.
