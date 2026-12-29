# BE-D01 — Verified identity and controlled session issuance

**Base:** `139ec2075d0734de97efa07568f942164b3a42a5` (CQ-006).
**Exact target verification:** [CI 52562305763](https://github.com/ambrecht/minimaltype-backend/actions/runs/52562305763) passed all three jobs for cd852a931d7fae6fffa28ff62040a9823272a58d. Target GHC 9.10.3: 43 examples, 300 properties, 23-table restore and actual role probes.

**Scope:** isolated Haskell/PostgreSQL identity lifecycle, no public API or
delivery provider. CQ-006 exact target CI [52560161083](https://github.com/ambrecht/minimaltype-backend/actions/runs/52560161083)
passed all three jobs, including actual target migration and restore of 22 tables.

## Business workflow

1. Validate the candidate email and trusted caller discriminator.
2. Generate an unpredictable one-use challenge. Persist its SHA-256 digest and
   apply atomic address/caller rate limits. Return only an admitted delivery
   envelope to the future transport boundary, not to an unauthenticated client.
3. At explicit redemption, validate the token format, lock the challenge,
   check expiry and one-use status, serialize the exact verified issuer/subject.
4. Reuse an existing active verified identity or create an independent account;
   never link the legacy issuer by email alone.
5. Issue a new independent opaque access token and mark the challenge consumed
   in one transaction. Release the access token only after commit.
6. Authenticate against the digest, current absolute/idle deadline, revocation
   and active account. Existing owner-lock/write revalidation remains mandatory.

`Identity.Token` centralizes CSPRNG, canonical token format and hashing.
`Identity.Login` coordinates request/redeem operations with typed expected
input errors, no Show instance for raw tokens or delivery envelopes; SQL errors
remain failures, not successful logins. `Identity.Context` exposes no unchecked
account context constructor. Concrete PostgreSQL queries stay at the named
identity persistence boundary; no framework or dependency was added.

Migration 006 is additive, using a distinct NOLOGIN/NOBYPASSRLS issuer with
narrow column grants, fixed search paths and no runtime role membership.
It removes the auth runtime's previous direct token insertion/touch/raw read
authority. The issuer cannot read original texts or reassign an identity;
actual role checks verify these denials. Account creation, challenge use and
session insertion roll back together on a forced token digest collision.
Existing read/export vs paid-write entitlements remain unchanged; a fresh
identity receives no paid entitlement.

## Policy and limitations

- 48 CSPRNG bytes encoded as 64 unpadded base64url characters; persist SHA-256,
  never the plaintext challenge/access token. Server-issued format is a strict
  subset of the approved wire length range; arbitrary legacy tokens are not
  automatically imported or accepted by this isolated identity issuer.
- Challenge expires after 15 minutes; fixed 15-minute buckets admit at most
  5 requests per canonical address and 20 per trusted caller. Keys are HMAC
  SHA-256 with injected >=32-byte secret and dimension separation. No raw
  remote IP/caller stored. The candidate email itself is stored for verification.
  Conservative ASCII dot-atom/DNS subset, local part case preserved; SMTPUTF8
  and account linking intentionally not enabled.
- Historical D01 policy: 30-day stored expiry, seven-day effective cutoff without touch.
  Superseded by [BE-D03-T01](QUALITY_CYCLE_BE-D03-T01.md), which fixes P0 to an exact
  non-renewable 168-hour issuance deadline.
- This is not a deployed login service. No real email, external service,
  plaintext credential or private manuscript was used. The future delivery
  adapter must never expose tokens or account existence in a request response.
  Explicit POST confirmation, generic observable response/timing, trusted
  network/proxy metadata, stable secret provisioning/rotation, bounded expiry
  cleanup, retry policy and re-auth/rotation remain required before release.
- The narrow SQL capability assumes a trusted backend runtime; DB roles alone
  do not prove mailbox ownership. A delivery provider and trusted HTTP boundary
  must be separately tested and approved. No old account is migrated or merged.

## Actual verification

Local GHC 9.6.6, PostgreSQL 17.12, Ormolu 0.7.2.0, immutable migration manifest.

- `scripts/run-native-lab.sh --randomize --seed 731711` and
  `scripts/run-native-lab.sh --randomize --seed 148222`: each 43 Hspec examples,
  0 failures, 300 generated property cases, 1 separate recovery-seed example.
  Includes actual concurrent challenge redemption (one winner), different links
  for same verified identity (one owner), address/caller atomic limits and
  window reset, malformed/expired/replayed/deleting-account rejection, exact
  digest and expiry, revocation, legacy issuer separation, collision rollback,
  direct privilege denials, existing archive/sync/search and Unicode tests.
- Reproduced historical auth-runtime excess in a rollback transaction before
  migration 006; six verified migration entries, previous five SQL files
  unchanged. Checksum drift, interrupted migration and nonempty upgrade tests pass.
- Fresh cluster recovery now fingerprints 23 tables including actual verified
  identity, challenge, hashed token and rate limits plus an exact original.
  Schema/roles/grants/policies match, both privilege probes pass again,
  owner-only original receipt access proven, truncated restore fails closed.
- Strict native compiler check, negative arbitrary AccountContext compile
  probe, `scripts/check-haskell-format.sh check`, nine JSON schema tests,
  loopback health pass. No HTTP identity test, provider integration, latency
  benchmark, real account or physical-device validation claimed.
- Target GHC 9.10.3/Stack LTS24.71 CI passed on the exact BE-D01 commit above.

## Primary references consulted

- [OWASP Forgot Password](https://cheatsheetseries.owasp.org/cheatsheets/Forgot_Password_Cheat_Sheet.html):
  analogous challenge entropy, expiry, one-use and rate-limit requirements;
  generic responses are a future HTTP gate.
- [PostgreSQL 17 explicit locking](https://www.postgresql.org/docs/17/explicit-locking.html):
  transaction-scoped advisory lock and account/challenge row locks.
- [PostgreSQL 17 INSERT](https://www.postgresql.org/docs/17/sql-insert.html):
  atomic conflict update and bounded request-counter serialization.

## Code Quality Guide §18

| Criterion | Evidence/status |
| --- | --- |
| Current source/contract | Guide, exact parent, auth contract and targeted source checked. |
| Scope/reason | Actual excess credential authority reproduced; only isolated challenge/issuance added. |
| Names/format/types | Named steps, opaque tokens, typed input errors, explicit SQL, pinned formatter. |
| Abstractions | Two concrete modules and existing transaction boundary, no speculative abstraction. |
| Boundaries | Identity-only access; no HTTP or delivery implementation; no archive dependency. |
| Original integrity/isolation/local flow | Existing native suite and restore pass; no frontend change. |
| Errors/effects | Invalid challenges fail closed, real collision rolls back, no raw token logging. |
| API/migration | No changed wire contract; add migration 006, earlier five immutable. |
| Executed gates | Local strict, format, schema, native/database tests; exact target CI passed. |
| Security/privacy | Actual roles, two accounts, concurrent rejection, no real data. |
| Limitations | HTTP/provider/cleanup/session renewal/release remain open as above. |
| Documentation | This report and prioritized backlog. |
| Diff review | Only scoped source, migration, tests/lab tooling and docs. |
| Production | Unchanged; no costs or external provider. |

Next BE-D02: bounded identity lifecycle/cleanup and authenticated transport
boundary, followed by isolated private archive HTTP vertical slice (CQ-007).
No production release before all actual gates and explicit approval.
