# CQ-004 — reproducible Haskell toolchain and mechanical formatting

**Base:** 5bdcb0d35a788729431587959581cd670049fa03.
**Guide:** CODE_QUALITY_GUIDE.md v1.0, unchanged, read in full before the work.
**Scope:** format all Haskell source mechanically (separate source-only commit), pin and
check a single formatter, lock the approved Stack snapshot, and execute the same
synthetic PostgreSQL tests on both compiler paths. No feature or domain change.

## Decisions and evidence

- The native Debian 13 compiler remains the fast supplemental GHC 9.6.6 gate.
  Target Stack LTS24.71 resolves GHC 9.10.3. Stack generated and validated the snapshot
  lock file (SHA-256 57e776c19b7441fde3bd411961223be78c2e67d39f7394f721397b7a17d418d2).
  An explicit local no-install target resolution confirms the correct required compiler
  and reports S-6362 when it is absent. This is not a successful target build.
- Ormolu 0.7.2.0 from the existing signed Debian snapshot, package SHA-256
  d3253f7b76f4e505a1cdfea5b677cb15780a1e79497bacd97caf8a7307f03;
  upstream https://github.com/tweag/ormolu. Development-only, not a runtime dependency.
  The tool's AST-safe formatter was actually executed in inplace mode across every
  application/library/test Haskell file. Check mode passed. Parent 15 files, 915 lines,
  124 lines above 100 characters; formatted 15 files, 1113 lines, 111 long lines.
  Formatting alone does not solve abbreviated names, long SQL or compressed business
  decisions; CQ-010/011 remain explicitly separate.
- Stack 3.11.1 official x86_64 binary, verified against upstream release asset SHA-256
  67c66e918801c41ae4d286b1c91f9124f691c1c7d56071b53889cf4a5c667550.
  Download: https://github.com/commercialhaskell/stack/releases/tag/v3.11.1.
  The version was actually executed locally; no global installation.
- Target Stack uses the same isolated PostgreSQL 17.12 fixture and test entry point
  as native GHC. The runner explicitly removes inherited loader path for Stack,
  checks compiler 9.10.3, rejects lock writes, builds with tests, then runs the full
  randomized suite and localhost-only health route. The target CI job is independent,
  standard public repository runner, exact locked snapshot, no secrets, no deployment.
- No migration, query, domain logic, contract, credentials or runtime dependency change.

## Executed local checks

- Ormolu baseline check demonstrated unformatted source; full mechanical formatting and
  check passed; reformatting is idempotent.
- Strict native source compile, negative unsafe identity constructor probe, real native
  PostgreSQL integration, property cases and localhost health: 29 Hspec examples,
  2 x 100 QuickCheck cases passed after mechanical format.
- Shell syntax, YAML parse, Stack binary SHA/version and lock resolution passed.
- Target compiler not installed on the limited local workspace; remote target-stack
  job is the required independent execution path. Its actual outcome must be
  verified on the exact commit before marking CQ-004 fully complete.

## Guide §18 acceptance

| Criterion | Disposition |
| --- | --- |
| Current source and contract inspected | Yes; exact verified base, guide and approved snapshot. |
| Concrete reason, limited scope | Toolchain and mechanical format; no concurrent feature changes. |
| Names, formatting, types, flow | Formatter gate passes locally. Existing semantic readability and query layout still CQ-010/011. |
| Useful abstractions | No new business abstraction. One common native/target synthetic lab. |
| Module boundaries | Unchanged. |
| Original integrity, isolation and local WRITE | Existing native suite including roles, exact original and concurrency passed. |
| Expected errors/effects | Unchanged; compiler/version/lock mismatch fail explicitly. |
| API/schema/migration compatibility | No changes. |
| Relevant tests actually executed | Native and format passed; target CI must be observed. |
| Security/Privacy | Only disposable local DB and loopback health, no original data or credentials. |
| Risks/exceptions | Target Stack not yet proven; no production acceptance. |
| Documentation | This report and backlog maintained. |
| Diff hygiene | Source-only formatting commit followed by tooling/docs. No caches or binaries. |
| Production | Unchanged. |

Next: verify CQ-004 target CI, then least-privilege storage and recovery gates. Continue
focused Haskell and SQL process refactors as separate tested commits in priority order.

### First remote attempt and correction

Run 52551015564 on `dc7f73f48b9c45e9648dc9a55cd98fde79e5dde2`:
native format/compiler/DB job passed; adapter job passed; target job stopped
before installation with Stack S-7613 (parent directory /tmp owned by another user).
It did not compile the target. The runner now creates its own mode-0700 Stack
root first and rejects a symlink/non-owned directory. Stack's ownership guard is
not disabled. Local owner/mode check and snapshot resolution succeeded up to the
expected missing compiler; fresh target CI must verify the corrected full path.
