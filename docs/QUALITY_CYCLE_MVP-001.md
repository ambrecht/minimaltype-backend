# MVP-001 — Independently startable isolated backend

**Base:** `c3886d93229c8189db8851da46f19f8801eb723b`, BE-F03, all
three jobs [CI 52600131004](https://github.com/ambrecht/minimaltype-backend/actions/runs/52600131004)
passed. The founder's 29 December 20:43 directive prioritizes actual
MVP-0 product use above advanced features. See [MVP-0 backlog](MVP0_BACKLOG.md).

## Scope

Build and run a separate **local synthetic-only** test service using the
already verified domain, HTTP and database modules. The ordinary executable
remains health-only. Not a hosting or production configuration.

- `dev/MvpMain.hs` is a distinct executable with loopback HTTP :8788,
  existing private WAI/Servant routes, 16 admitted sockets, E02 bounded
  request/response and role connection slots, statement/lock limits,
  readiness/liveness and SIGINT/SIGTERM shutdown. No real email, remote
  database, administrator fallback, raw log body or credentials.
- `scripts/mvp-lab.sh` uses a dedicated marked owned mode-0700 directory,
  separate PostgreSQL 17.12 loopback port :58718, SCRAM-only dedicated
  role credentials and distinct random persistent cursor/rate keys, all
  mode 0600. Both script and runtime verify marker/database/role/connection.
  No external DATABASE_URL, TCP external listener, published port or trust
  auth. The initial local Unix socket was attempted and actually failed
  under this cloud sandbox (EPERM); the separate authenticated loopback
  instance succeeds without relaxing identity/ownership. Failed empty
  state was retained separately, not silently deleted.
- Only `writer@mvp.invalid` and `second@mvp.invalid` synthetic delivery
  files are written atomically to the private mailbox directory. Normal
  challenge issuance/redeem/rate limits still apply. The developer/operator
  explicitly reads that one-time test code and explicitly grants a
  previously verified synthetic identity Cloud permission. New identity
  does not implicitly obtain entitlement.
- Apply exact ordered canonical 10 migrations with hash check and pending
  ledger; no historical migration changed, interrupted/mismatched ledger
  refuses restart. Ordinary service restart neither recreates nor clears
  the database. Test runner chooses a fresh distinct marked
  `.mvp-lab-tests/test-UUID` state rather than repeatedly consuming the
  founder's synthetic rate quota; stops its own processes, retains test data
  for inspection. Reproduced actual stale-code/entitlement test failure
  after repeatedly using the same fixed account in the founder's state;
  fixed isolation rather than bypassing rate limits.
- Source-only CI native job adds real standalone service acceptance. Target
  Stack compiles the separate development executable. No new hosting
  infrastructure or production dependency.

Consulted [PostgreSQL 17 password authentication](https://www.postgresql.org/docs/17/auth-password.html)
and [pg_hba.conf](https://www.postgresql.org/docs/17/auth-pg-hba-conf.html);
loopback SCRAM is a local operating boundary, not production TLS. Previous
BE-F03 browser proof used the same shared backend application.

## Running the local service

On the disposable Debian 13/x86_64 environment (non-root; suitable WSL/Linux):
`scripts/provision-lab.sh` verifies/extracts pinned official packages. Then:

    scripts/mvp-lab.sh serve

The executable runs foreground, no remote access. Press Ctrl-C to stop the
HTTP service; explicitly stop the local database with:

    scripts/mvp-lab.sh stop-db

Start again with the same command; the database and application keys remain
in `.mvp-lab`. Supported synthetic operator commands (while DB running):

    scripts/mvp-lab.sh mail writer
    scripts/mvp-lab.sh grant writer@mvp.invalid

Use **mail** only after requesting a login in the local UI. Paste the one-time
code into explicit redemption, never into a server URL or a log. After
redeeming the synthetic identity, the explicit **grant** enables Cloud for
seven days. Also supported: second synthetic account. Do not copy mailbox,
keys, passwords or database into a repository, screenshot or shared artifact.

## Executed acceptance

Native GHC 9.6.6, PostgreSQL 17.12. Two uninterrupted fresh-instance runs
of `python3 test/mvp-instance.py`: actual start/readiness, anonymous and
cross-origin rejection, synthetic login/replay refusal, explicit entitlement,
201 archive/200 retry, exact Unicode/NUL UTF-8 and SHA-256 independent GET,
owner-isolated access, controlled service shutdown, full PostgreSQL stop
and reopen without reset, retained original and operation receipt, logout
and revoked-token refusal. Both passed. Strict GHC compile and negative
identity probes, pinned Ormolu; native full regression 52 Hspec/400
properties, eight actual HTTP operations/17 deferred, ten migrations,
23-table fresh-cluster archive/identity/snapshot Restore; nine contract
schema tests. Existing BE-F03 optional real-browser checks previously
executed separately. Exact target CI on the newly published commit remains
a distinct acceptance gate.

Actual frontend work is a separate private, locally assembled MVP copy
(not included in this public backend repository). No existing app, old
backend, account or Production changed. MVP-002–006 require own acceptance
and a private access decision before any hosting. No production mail/TLS,
billing, actual user credential or operational production release claimed.

## Quality Guide §18

- [x] Actual base, code, contracts, relevant tests and role boundaries read.
- [x] Bounded composition only; shared business modules and invariants retained.
- [x] Explicit local failure, guard, key/mail/entitlement and shutdown semantics.
- [x] Native compile, format, real persistent service, regression, security
  and schema checks executed. No real data or external costs.
- [x] Source-only review, no secret/state inclusion; explicit known limitations.
- [ ] Exact target CI and separate full product MVP acceptance.
