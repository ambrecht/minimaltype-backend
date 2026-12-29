# CQ-005A — Least-privilege ownership of identity functions

**Base:** d79e628fc857ce8beaa2129997bf7aa04bf97974.
**Scope:** additive migration 005 for the two existing SECURITY DEFINER functions,
and actual PostgreSQL role/upgrade tests. No account creation, token issuance,
login, migration runner, API or production deployment. Code Quality Guide v1.0,
the verified account contract and current migration chain are binding.

## Reproduced risk and engineering decision

In the disposable lab, after migration 004 and before 005, a direct pg_proc /
pg_roles query reports both `context_token_valid` and `revoke_token` owned by a
superuser. This is elevated definer ownership in the test foundation, not a
claim that a live instance has been exploited.

Migration 005 creates two NOLOGIN, NOINHERIT, NOSUPERUSER, NOBYPASSRLS principals.
The validator receives only SELECT on credential hash, owner, revocation and
expiry/last-seen fields plus execute on current_owner. The revoker can read
the token identity, update only revoked_at, and acquire the existing per-owner
account lock. It cannot read manuscripts, edit token expiry, create accounts,
change the account counter, create schema objects, or be assumed by runtime
roles. The app and auth roles retain separate function execute permissions;
PUBLIC receives neither. Both functions explicitly use a trusted search path
with pg_temp last.

PostgreSQL requires an UPDATE column privilege for SELECT FOR UPDATE.
The FORCE RLS accounts table grants the revoker SELECT(owner_id) and
UPDATE(sync_seq) solely to acquire that lock; the dedicated UPDATE policy
uses WITH CHECK(false) to forbid a changed row. The real database test
successfully locks the owner and rejects mutation. Existing app policies,
transaction lock order and queries are unchanged. The two owners are separate
because the validation function must not gain credential mutation permission.
No runtime role is granted membership; the temporary CREATE privilege required
for the function-ownership transfer is revoked in the same migration.

Primary technical sources actually consulted:
- [PostgreSQL 17 — CREATE FUNCTION, security definer](https://www.postgresql.org/docs/17/sql-createfunction.html)
- [PostgreSQL 17 — SELECT, locking privileges](https://www.postgresql.org/docs/17/sql-select.html)
- [PostgreSQL 17 — CREATE POLICY, USING and WITH CHECK](https://www.postgresql.org/docs/17/sql-createpolicy.html)

## Tests and migration integrity

- Real isolated GHC9.6.6 / PostgreSQL17.12 lab: migration 005 applied to a
  nonempty synthetic account/original/credential. Exact original bytes,
  archive sequence, owner, token hash, family and timestamps unchanged.
- Catalog probe: correct owner names, safe role flags, fixed search_path,
  no runtime membership or schema CREATE, no PUBLIC execute, correct
  app/auth entry-point separation.
- Actual SET ROLE checks: validator cannot read manuscripts, update tokens
  or read unrelated family fields; revoker locks owner, cannot update
  counter, read manuscripts or extend token lifetime.
- Actual runtime scope: empty owner and a different owner fail closed,
  valid own synthetic credential succeeds even with caller search_path
  changed and a temporary shadow auth_sessions table.
- Existing native Hspec run, seeds 731711 and 148222, 34 examples passed
  including real two-account isolation, entitlement expiry, concurrent
  revocation under owner lock, exact originals, replay, rollback, search
  retry, shared read locks, and three properties x100. Strict compile and
  negative forged AccountContext probe passed; localhost-only health passed.
- New target-stack CI required on the exact new commit after integration,
  not inferred from previous success.

No historical migration was modified. Migration 005 deliberately fails if a role
name already exists; deployment-level role provisioning, ownership drift checks,
backup/restore and controlled runner remain CQ-006 release prerequisites.
Existing auth role can still INSERT token rows and update last_seen; dedicated
challenge/issuance policy is part of later Identity work. This scoped change
does not enable real authentication or claim a full security audit.

## Guide §18 acceptance

| Criterion | Evidence/status |
| --- | --- |
| Current source, scope, contract | Exact base, policy and current migration chain checked. |
| Readable control flow and SQL | Named explicit role/owner grants; multiline SQL with dedicated comments on lock-only privilege. |
| Justified abstraction | Two distinct non-login principals for read vs revoke, no generic RBAC framework. |
| Module boundaries | Existing identity API and transaction flow unchanged. |
| Integrity, user isolation, local WRITE | Real synthetic nonempty upgrade and 34 regression examples passed. |
| Errors/effects | Denied privilege and role mismatch explicit; no new API effect. |
| Compatibility | Additive migration, no historical DDL/API changes. |
| Actual verification | Native tests and SQL security assertions executed; target CI must be observed. |
| Security/privacy | No production data, no role login or membership, scoped entry points. |
| Risks/exceptions | Migration runner, backup/restore, actual identity issuance and deployment remain open. |
| Documentation | This report and backlog maintained. |
| Diff/production | Only migration, disposable tests and documentation; no secret, real data or deployment. |

Next CQ-006: canonical migration chain, controlled version/checksum ledger, schema
drift checking and verified isolated backup/restore; then D identity issuance.

### Verified target acceptance

[CI run 52557506419](https://github.com/ambrecht/minimaltype-backend/actions/runs/52557506419)
completed SUCCESS at 17:07:55 CET on exact commit
`4eb290d59af216081198d7c777cebe14ecec715e`. Native and adapter jobs passed.
Target job 162615750993 explicitly ran GHC9.10.3, the nonempty identity upgrade,
dedicated SECURITY DEFINER ownership/role probes, 34 Hspec examples, 3×100
property cases and the real health route successfully. The qualified Sync
imports removed the project warning without relaxing -Werror. This verifies
CQ-005A and the runtime readability refactor at that commit; production
identity issuance and release approval remain open.
