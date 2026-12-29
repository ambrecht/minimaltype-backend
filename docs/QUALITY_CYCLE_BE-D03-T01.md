# BE-D03-T01 — Consistent fixed session deadline

**Base:** `680fb1aaeffde650323471519023617170697646`.
Independent review supplied by the founder at 19:17 CET identified the
30-day advertised deadline versus a seven-day effective cutoff with no renewal.
The exact BE-D03 [CI 52582830376](https://github.com/ambrecht/minimaltype-backend/actions/runs/52582830376) passed all three jobs with 44 Hspec/300 properties, seven HTTP acceptance groups and 23-table recovery. The first private HTTP transport is already implemented in BE-D03; this
correction precedes the authenticated account/archive vertical slice.

**Exact target verification:** [CI 52585127746](https://github.com/ambrecht/minimaltype-backend/actions/runs/52585127746) all three jobs passed for 6ea33ffe8309212773eb004c83a2acfd1027f149. Actual GHC 9.10.3: 45 examples, 300 generated cases, 23-table recovery, reproduced historical failure and exact new deadline.

## Reproduction and concrete policy

A new real HTTP regression against the exact D03 behavior failed:
the stored interval was **2,592,000 seconds (30 days)** instead of 604,800.
In the real PostgreSQL upgrade test, the original 006 issuance returns the
30-day timestamp, but after aging last_seen_at by 169 hours authentication
already rejects it while its advertised expiry remains in the future.

P0 chooses a fixed **seven-day / 168 elapsed-hour absolute and effective
lifetime** from actual verified issuance. No touch/sliding idle/refresh/
rotation. Previously issued synthetic credentials retain the earlier of
their stored expiry and the 168-hour last-seen cutoff. The 30-day maximum
proposal is deferred until a separate reviewed renewal mechanism exists.
The server may revoke earlier; the frontend must honor 401 even before
expiresAt. At expiry reauthenticate explicitly, never force a local user
to log in or discard the local archive or pending Cloud operations.

The new additive migration 008 replaces three existing functions in place
without changing their owners, granted runtime operations or transaction
order. The common invoker-only deadline function is called by the non-login
issuer and token-check roles. New rows set created_at and last_seen_at
to the same explicit post-lock issuance instant and store/return the
same calculated expiry. Only the issuer receives the additional **INSERT**
column permission for created_at; no runtime gets a write or touch privilege.
Initial authentication and in-transaction credential revalidation both use
the same elapsed cutoff and stored expiry, checking real time. Daylight-saving
calendar changes cannot shift an elapsed 168-hour deadline. Existing stored
credentials are not modified, extended, regenerated or revived. The prior
seven migration files remain unchanged.

## Delivery failures and frontend contract

The isolated HTTP delivery callback is strictly after commit of the request
admission and challenge. Failed delivery returns scrubbed 503; the admission
budget remains spent. Four more failed sends reach the five-address limit;
a sixth valid request yields generic empty 202 without delivery. No automatic
retry/refund or speculative messaging system. Because mail delivery is not
idempotent, a frontend must not automatically loop on 503. It should allow
a deliberate request for a new link, subject to the rate-limit window.
The backend must not expose raw delivery diagnostics or infer successful
delivery from unconfirmed provider state. Real durable mail handoff,
provider error/status/timing equivalence, trusted per-IP metadata and
retry policy remain required before release.

The approved login-token JSON schema already expresses an exact UTC timestamp,
not a 30-day minimum. There is no wire shape, path or status-code change.
The frontend integration contract now explicitly specifies actual expiresAt,
server 401 precedence, local independence and no implicit renewal. The currently
existing old frontend/authentication service is not migrated or deployed
in this package. The production BFF and explicit interactive browser confirmation
are separate future gates; do not treat synthetic scanner confirmation evidence
as a production browser result.

## Executed evidence

- Failing reproduction on parent, real PostgreSQL/HTTP: 2,592,000 seconds
  although the 7-day cutoff denies later access. Historical behavior reproduced
  again in the nonempty 008 migration lab.
- 008 retains an actual expired preexisting credential's owner, identity,
  digest, stored expiry and last-seen timestamps; never revives it.
- SQL security probe confirms only the two non-login roles can execute the
  pure deadline helper. Actual March and October daylight-saving boundaries
  under America/New_York preserve the precise elapsed-hour deadline; same
  role and helper checks run after fresh-cluster restore.
- Hspec: an already-authenticated context, aged using a synthetic guarded
  fixture, fails both subsequent authentication and real archive mutation.
  Existing absolute expiry/owner-lock/revoke race checks still pass.
- Actual HTTP: issued expiresAt matches stored deadline to the millisecond,
  expires_at-created_at = 168 hours, created_at = last_seen_at, expired bearer
  denied, explicit verification again issues independent bearer for same account,
  old bearer remains unusable. Failed delivery consumes the already committed
  address budget. All previously tested HTTP groups remain green.
- Native GHC9.6.6/PG17.12: two randomized seeds 731711 and 148222, each
  45 Hspec examples, 300 Property cases, seven prior HTTP acceptance groups
  plus deadline and delivery-budget checks, selected recovery seed, all
  eight migrations, actual role probes and 23-table fresh-cluster restore.
  SHA manifest, immutable original/receipt, schema/ACL/roles, truncated backup
  rejection and health pass. No production data. Strict compiler/negative
  AccountContext probe, Ormolu0.7.2.0, nine schema tests and shell syntax pass.
- Exact target GHC9.10.3/Stack LTS24.71 CI passed on the commit above.

## Code Quality Guide §18

| Criterion | Evidence/status |
| --- | --- |
| Source/contract | Exact current source, guide, auth/JSON schemas and review read. |
| Scope/reason | Actual reproduced discrepancy; fixed deadline and delivery budget tests. |
| Readability | Named deadline function, shared predicate, actual issuance timestamp explicit. |
| Abstractions/boundaries | One pure SQL helper, no refresh framework or new service. |
| Integrity/isolation | Legacy rows untouched, original/receipt and archive race suites pass. |
| Effects/errors | Credential expiry denies, no renewal, failure does not refund rate limit. |
| API/migration | 008 additive, seven previous immutable, unchanged wire shape; contract docs clarified. |
| Tests | Native, HTTP, recovery, strict, format, schema pass; exact target CI passed. |
| Security/privacy | Actual roles/denials/DST/revocation, synthetic only. |
| Limits | Actual browser BFF, mail delivery/timing and operational policies are open. |
| Documentation | Auth contract, CHANGELOG, backlog, historical evidence and this report. |
| Diff/production | Bounded SQL migration, fixtures, tests and docs only; no real service or cost. |

Next CQ-007A / BE-E01: authenticated account, archived-original receipt and
typed complete original read via real private HTTP.
