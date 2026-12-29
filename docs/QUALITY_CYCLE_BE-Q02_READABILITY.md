# BE-Q02 — semantic readability of the Haskell backend

**Base:** 8e61d418528117c85e4a6cdf894da0ae90d0d867.
**Scope:** runtime Haskell process/SQL refactoring after the separate mechanical
Ormolu commit, with additional tests. This is not a new domain capability or a
migration. The mandatory Code Quality Guide v1.0 and approved API contract were
read and remain unchanged. Current product remains experimental.

## What changed

- Core: separate error variants and meaningful identifier names.
- Identity: validate/hash credentials, look up active account via auth connection,
  then construct the opaque capability. Fixed clock, token age, revocation,
  role boundary, private constructor are preserved.
- Entitlements: operation-specific decision then explicit entitlement lookup,
  with retained read/export and destructive-operation refusal unchanged.
- Transaction: set owner context, lock active account, revalidate credential,
  check capability, return sequence; clear typed rejection boundary. The owner
  lock still precedes the credential recheck, and no new transaction is created.
- HTTP JSON: bounded scalar-object decoder (Aeson public token API established
  in preceding compatibility commit), named transport record, strict parsing,
  UUID/header binding, verified original, canonical dates and domain validation.
  No authentication or HTTP endpoint added or exposed.
- Writing: exact-byte and UTF-16 limits written as named guards, record layouts,
  explicit immutable fingerprint and DTO generation. Archive/replay top-level
  flow uses meaningful names and guarded exact-operation/reference/original checks.
- Sync: explicit context, frozen high-water, bounded ordered query, row decoding
  and pure contiguous-window validation. No wire cursor or snapshot claim.
- Search/Archive/identity/entitlements/sync SQL: structured clauses within
  parameterized Haskell strings, explicit statement boundaries. All 26 runtime SQL statements were compared as multisets by module, stripping only Haskell string gaps and whitespace outside quoted SQL values; the SQL tokens and parameter order match. Actual native role, clock, locking, archive, rollback and search tests also pass.

## Measurement and regression evidence

All runtime library/app Haskell files (14) now use pinned Ormolu. The formatted
base has 847 source lines, 39 above 100 characters (longest 443); readable
candidate has 1155 lines, **zero above 100**, longest 100. This is a scope-limited
readability measure, not a quality score or proof of behavior. The historical
test suite and immutable SQL migration history are deliberately not globally
rewritten in this change. Test-fixture readability remains CQ-013; old migrations
must not be silently edited.

33 examples passed before the Aeson compatibility rebase; after rebase, 34
examples passed including the new strict scalar-JSON test. Four readability
regressions cover invalid canonical timestamp/header, invalid cursor windows,
max Int64 handling and contiguous bounded-window property. Three QuickCheck
properties, 100 generated cases each. Actual target warning for partial head in the parent concurrency test fixed with explicit result matching and local Cabal -Werror gate. Actual native GHC 9.6.6 and PostgreSQL 17.12
role/transaction/concurrency/search retry tests; random seed 731711, repeated
with 148222 after final layout changes. Strict compile, negative unsafe
identity-constructor check, Ormolu check, 9 schema tests and localhost health.
All test data synthetic.

## Quality review (§18)

| Criterion | Status/evidence |
| --- | --- |
| Current source, contract, concrete scope | Reviewed exact base, approved OpenAPI/schema references, relevant auth/error/sync contracts and guide. |
| Readable names, types and flow | Runtime modules transformed; explicit domain flow; no line >100 after Ormolu. |
| No speculative abstractions | Helpers express actual validated fields, account lock, cursor/page or immutable serialization. No new framework. |
| Module boundaries | Existing domain/contract/persistence separation and exports retained. |
| Original integrity, privacy and isolation | Native exact bytes/fingerprint, same-text distinct IDs, replay, independent accounts, expiry/revocation and rollback passed. |
| Error/effect semantics | Typed error categories, SQL parameter binding, common owner locks and atomic archive unchanged. |
| API/schema/migration compatibility | No contract schema or applied migration changes; 9 schema checks passed. |
| Reproducible tests | Native GHC9.6.6, PG17.12, Ormolu0.7.2.0. Parent target GHC9.10.3 CI run 52552111141 passed; mandatory CI for this final refactor remains a separate gate until observed on the exact commit. |
| Risks/exceptions | No production performance or security audit, backup/restore, real auth/HTTP or frontend integration claim. |
| Documentation and diff hygiene | Scoped code/refactoring/test changes only, no private text or secrets. |
| Production | Unchanged. |

Next: complete target Stack gate and then CQ-005/006 least-privilege
SECURITY DEFINER ownership, canonical migration/restore evidence. Incremental
test-fixture readability is separately tracked, not mixed with domain behavior.

### Target compiler warning gate found a compatibility issue

CI run 52554924859 on `d79e628fc857ce8beaa2129997bf7aa04bf97974`:
native and adapter jobs passed; locked GHC9.10.3 compiled dependencies and reached
the project, then correctly failed the fatal project warning in Sync.Domain:
`Data.List (foldl')` became redundant because GHC9.10's Prelude also exports
foldl'. Both Sync.Domain and Sync.PostgreSQL now use explicit qualified
`List.foldl'`, which is available in both GHC9.6.6 and GHC9.10.3.
No warning suppression or relaxation of -Werror. A new complete CI run is required
to verify the corrected target path; the earlier CQ-004 target success remains
valid for its own commit.
