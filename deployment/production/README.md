# GENESIS isolated production-stage candidate

Not an approval to deploy. This package assembles the separate production-candidate executable; existing Alpha, main, public Vercel, Nginx, real accounts and manuscript data are untouched. It is an isolated **stage/lab** with no published ports, no external database networking and no synthetic identity fixtures in the runtime image. The internal entry and archive WAI guards require actual IPv4 loopback plus exact distinct virtual Hosts and server-only credentials. A BFF acceptance test must execute its server-side adapter in the same disposable network namespace as the backend (e.g. sidecar `network_mode: service:backend`); Docker host-port forwarding or replacing peer checks with forwarded headers is not supported. Browser-facing ingress remains a separate decision and test.

## Exact package gate (CI only)

- Worktree clean, exact SHA; pinned linux-amd64 base + PostgreSQL 17.12 digest + checked GHC 9.10.3 Stack lock. `bash deployment/production/assemble-stage.sh` creates `production-stage-release.tar.gz` and SHA-256. Separate candidate workflow builds and runs `bash deployment/production/test-stage.sh production-stage-release` before uploading the artifact for seven days. It does not publish or deploy. Package manifest includes image ID and source SHA; future apt inputs can change, so artifact hashes identify the checked build rather than promising reproducibility across dates.
- Fresh disposable DB and stage marker are mandatory (`mt_genesis_production_stage`, `prod_stage_admin`, `public.prod_stage_marker`, exact value `MINIMALTYPE_PRODUCTION_STAGE_ONLY`). Admin role is never mounted into backend; separate generated 256-bit SCRAM passwords and service/cursor keys, 0400 mode and explicit numeric runtime ownership. `prod_stage_app` inherits only `genesis_app` and `genesis_prod_context_api`; bearer only `genesis_prod_bearer_api`; entry only `genesis_prod_entry_api` and `genesis_prod_lifecycle_api`; no member may set those group roles or grant them, no legacy logins or Alpha owner. `verify-roles.sql` fails closed on permission drift. No real owner provisioning step.
- `migrate.sh` checks exact hash manifest and contiguous versioned ledger prefix, serializes with advisory lock, retains pending failure marker. Already-applied migrations are never replayed; repeat must be idempotent. Exact role SCRAM logins tested. Pending migration or unexpected role/marker requires investigation, not automatic repair.
- Fixed candidate budget: PG cap12, reserve3, work archive2/bearer1/entry1 plus three independent reserved probe connections. This is bounded isolated capacity, not a production sizing promise. Compose memory 384 MiB database/512 MiB runtime, 0.5 CPU each, no auto-restart. `healthcheck.sh` uses authenticated archive readiness over internal loopback (key in curl stdin only), independent supervised role observations; separate real stress/fault/soak gates are mandatory. Bounded logs exclude request payloads/tokens/keys/manuscripts; health failures and OOM conditions need redacted alerting before deployment.
- Container smoke checks no published ports, separate unauthorized entry/archive denial, valid entry transport rejects malformed body, authenticated readiness and recovery after process restart. A separate integrated BFF/actual WebAuthn/independent archive acceptance is required; malformed-body security smoke is not authentication acceptance.

## Recovery path

`backup.sh` produces a 0700 private directory using one exported repeatable-read snapshot for custom-format `pg_dump` and independent exact UTF-8 byte SHA-256 manifest. `pg_dumpall --globals-only --no-role-passwords` preserves role definitions without secret values; same-host backup is not disaster recovery. `restore-check.sh` runs only in an isolated `postgres:17.12-trixie` container with `--network none`, under a new cluster, and compares original manifests/checksums and exact role graph. It does not connect to a source or live DB. A real restored deployment requires a separately approved secret reprovisioning and tested authenticated sessions/recovery, not just original hash equality. No automatic backup pruning, real-data upload or recurring job in this stage. `export-encrypted-backup.sh` encrypts only to a separately verified full offline recovery-key fingerprint; no network upload. `backup-status.sh` reports age/free disk; configure monitoring and external alerting only after authorization. Measured RPO/RTO, independent offsite encrypted recovery test, full-state/application restore and tested failover remain mandatory before acceptance.

### Verified encrypted copy recovery (independent approved recovery host)

The exporter must possess only the confirmed recovery recipient public key, not the private key. Preserve the encrypted object's actual SHA-256 separately via an independently controlled trusted channel. On the offline recovery machine, use a protected GPG keyring with the matching private key (unlock interactively via its normal agent if needed), independently verify the full primary fingerprint, and create an owned mode-0700 destination parent. Do not copy private keys into the runtime or logs. For example, with operator-supplied verified paths and values:

```sh
export GNUPGHOME=/path/to/approved/offline/keyring
bash bin/decrypt-encrypted-backup.sh /path/to/copy.gpg "$TRUSTED_SHA256" "$VERIFIED_RECOVERY_FINGERPRINT" /path/to/private-parent/restored-backup
```

This copies and hashes the ciphertext before authenticated decryption, checks GPG's actual recipient primary fingerprint, accepts only the four exact regular tar members and independent file checksums, and atomically publishes a new mode-0700 restore directory. An incomplete/altered archive, wrong digest/key or existing destination fails closed. Mount the output read-only for the existing fresh `--network none` restore-check, never restore over a live database. Local test fixture keys are never shipped. The packaged CI drill exercises GPG public-only exporter and separate recipient homes, copies ciphertext, refuses wrong digest/key/tampering, then restores from the decrypted directory. This is a gate, not a passed result until that exact CI executes. Actual offsite transfer, key custody and measured operator recovery still require approval and proof.

**Measured test-only evidence on the a067ca baseline:** `MT_STAGE_CMS_PROOF=1 bash deployment/production/test/native-migrations.sh` passed in the isolated native PostgreSQL 17.12 lab using OpenSSL 3.5.10 standard CMS authenticated enveloped data (`aes-256-gcm`), fresh separate recipient keys/public certificate, copied ciphertext, actual wrong-recipient and tampered decryption refusal, byte-exact four-file recovery, and independent role/original-hash-verified database restore. This is not a replacement for the GPG operator/CI path. The local GPG agent socket is unavailable (`Operation not permitted`), so no GPG end-to-end pass is claimed here. The exact tar parser was independently exercised for intact, checksum-tampered, traversal, duplicate, symlink and incomplete synthetic archives.

## Release checklist (operator approval required beyond isolated stage)

1. Exact backend/entry verifier/frontend commits, CI and package hashes. Demonstrate test results on a fresh isolated database and prove anonymity, wrong scope, account binding, independent original/receipt/sync, deliberate retry, 100 distinct synthetic owners, three independent browser profiles, credential lifecycle and complete export. Verify private preview flags and rollback targets. No real data.
2. On approved target host, read-only preflight: CPU/memory/disk, actual DB and runtime versions/image digests, independent service health, exact listener/port ownership, Nginx config test, TLS certificate chain/expiry, stage/production separation. Do not query or print secret files, private request content or manuscripts. Current live server access and health are not verified by this package.
3. Approve an isolated stage resource budget and new database volume. Before applying changes, verify recoverable backup + separately controlled encrypted copy, full restore and RPO/RTO; preserve old service and volume. Never invoke `down -v`, purge or rollback migrations on real archives. Persist exact immutable release/credentials privately; install tested fresh staging service first. Do not reset existing users.
4. Review the real BFF-to-backend ingress architecture rather than equating loopback/Docker with an external TLS path. No externally exposed Haskell or database sockets. If an authenticated TLS termination/service proxy is later approved, require validated cert chain (no `-k`), exact host/method allowlist, strict header boundary and key separation, no logging private paths/bodies, request/rate/connection caps, CSRF/RP/origin/UV and cross-tenant negatives, real independent account reaccess and device recovery. No bypass of exact peer binding; review runtime changes and re-run all gates. No public activation automatically.
5. Independently validate private stage with synthetic owner: actual passkey, local save, cloud receipt, hash-verified independent read, offline/rejoin, logout/relogin, second credential, export and recovery. No genuine manuscripts before all required gates. Complete metrics/alert and outage/backup drills, measured performance and sustained workload; accept only after evidence and owner confirmation.
6. Rollback: close only the approved candidate ingress, preserve all volume/backup data; rollback image only on explicit compatible migration proof. Otherwise restore to a fresh isolated instance, never overwrite live DB. Verify retained text, hashes, role graph, recovery credential and exact old frontend/backend combination independently. Actual owner decides public production cutover.

## Evidence available now

Native PostgreSQL 17.12 stage adapter test (`bash deployment/production/test/native-migrations.sh`) actually passed on a disposable loopback cluster pair: 20 hash-verified migrations in prior candidate; new 21-migration candidate requires repeat test, repeat, SCRAM logins, pending-ledger and wrong-role refusal, exact synthetic original and separate restore role verification. Native test only substitutes mounted script/secret/backup paths and loopback port to fit the sandbox; it does not claim Docker, real TLS, full WebAuthn, actual host, encrypted offsite or production acceptance. The stage-container workflow is not passed until its exact candidate executes successfully.

## Actual redacted runtime diagnostics
The stage emits periodic bounded single-line JSON on stdout (10s default;
explicit private stage interval 1000–60000ms). Fixed fields: timestamp,
readiness/transition alert, aggregate status classes/503/aborted and latency
bins through WAI callback, admission totals/current/peak, per-role bounded
work/probe occupancy and health age. No body, route, request/user ID,
credential, cursor, key or SQL diagnostics; no public metrics endpoint; no
extra DB health probe. Logs are cumulative process counters, reset on restart.
A guarded actual native candidate fault drill disabled the disposable bearer
login, terminated only matching role+database sessions, verified 503 and
readiness_unavailable alert, restored login, verified Ready recovery alert
and independent retained state. External collector and actual alert delivery
remain an operations release gate, not implied by stdout.

## Explicit isolated stage invitation (operator only)
This is not public registration or a recovery bypass. On the approved
isolated stage only, with the exact staged DB/marker, prepare a new private
0700 output directory and explicitly allow one synthetic invitation:

```sh
mkdir -m 700 /path/to/private-stage-invitations
PROD_STAGE_INVITATION_DIR=/path/to/private-stage-invitations \
  docker compose --profile tools run --rm --no-deps \
  -e MT_PROD_STAGE_PROVISION_ENABLE=1 provision pilot-001.json --synthetic-cloud-day
```

The optional flag grants only synthetic stage cloud_sync for one day; no
billing. The new file is 0600, contains ownerId/one-use grant/expiresAt, and
must be conveyed privately by an authorized operator during the 15-minute
window. Never send or log grant in clear public channels. SQL stores only
grant digest and random immutable owner/handle; no old owner linking.
Existing filename/same in-progress name fails before mutation, no overwrite.
If process dies after commit but before artifact release, grant expires;
do not retry blindly or overwrite an account. No live or public provisioning
before separate explicit owner/lifecycle/host/physical acceptance. Fresh
native 22-migration actual script verified missing-enable/duplicate refusal,
exact hash-only owner grant and independent backup/restore. The exact new
container test remains pending.


### Private production database profile

After deployment approval, add `compose.production.yaml` to `compose.yaml` in a new private Compose project. Supply separately generated credentials and a separate backup directory in that project's environment file. The overlay selects `mt_genesis_production` on a dedicated `production_pgdata` volume, with automatic restart for the runtime and database. Haskell requires the production startup flag and the exact database marker during connection and readiness. It preserves the same restricted PostgreSQL role graph within the new cluster. The Stage profile keeps its original database, marker and startup flag.

The standard bootstrap order is DB, migrate, backend. Back up through the overlay's `backup` job. Pass `MT_PROD_DB_PROFILE=production` to `backup-status.sh` and to the isolated restore container. This selects the production backup name prefix and the exact database marker for restore. Both ports still bind inside the backend namespace. The production overlay still disables the synthetic Stage invitation command. A distinct initially empty production-account operator tool is described below; never run it on a live host without explicit owner approval. Host deployment, authenticating real owners, migrating historical manuscripts and assigning public ingress require separate approval and verification.

The package workflow exercises Stage and the production profile in disposable projects. It checks migration replay, authenticated Haskell readiness, isolation from public ports and Stage marker refusal at startup and a synthetic original through backup and independent restore. It also checks refusal of Stage backup and Stage restore against production data.

## Proposed controlled first real owner (separate operator tool)

Source-only successor of d12fc85 on `ops/controlled-first-owner-01`. This is not a production deployment instruction or approval. The production overlay keeps `provision` disabled and defines a separate, inactive-by-default `production-owner-tools` profile. The operator must explicitly confirm the exact released package, private production Compose project and separate DB marker, an **empty** genesis.accounts table, a retained verified backup and a designated first human account, stable app-domain/RP, independently accepted TLS production relay, and approved production access. Do not execute against an existing account, Stage, old legacy database, or unverified production service. This does not implement public signup/recovery.

After review and explicit production approval only, in the verified installed release directory use the existing production Compose env/project selectors (never guess or use defaults). Create a separate private 0700 owned invitation directory and configure `PROD_OWNER_INVITATION_DIR` to that exact path. Example placeholders:

```sh
PROD_OWNER_INVITATION_DIR=/absolute/private/owner-invitations \
  docker compose --env-file /approved/production.env -p APPROVED_PROJECT \
  -f compose.yaml -f compose.production.yaml --profile production-owner-tools \
  run --rm --no-deps -e MT_PROD_FIRST_OWNER_ENABLE=1 \
  provision-first-owner first-owner.json --confirmed-first-account
```

The 0600 output file holds a private one-use setup grant (15 minutes). Never print, send in chat, publish or log it; owner enters it directly in the approved application on its exact stable HTTPS domain. Never share the database/service keys or any account credential with the browser. The script generates a fresh opaque owner ID and handle and stores only the grant hash; transaction locks the account table and refuses nonempty state, wrong DB/version/profile/marker, mixed Stage flag, invalid parameters, existing filename or concurrent creation. No existing owner reassignment, privilege or recovery bypass. Failure after commit does not permit automatic retry; inspect safely and review recovery separately.

No Cloud/LIVE or billing entitlement by default. If and only if the owner expressly approves a bounded initial Cloud acceptance (no payment), append `--cloud-acceptance-day` to that first account invocation; it grants only `cloud_sync` for one day, never `live_publish`, and does not create a subscription. This optional flag cannot be used later or on an existing account. All eventual real paid access needs reviewed Billing/provider integration and no interruption of local writing or export.

CI executes both no-entitlement and explicit one-day entitlement cases on separate disposable databases and verifies exact file mode, hash/expiry/account linkage, negative guard checks, no duplicate/second owner, no LIVE, existing original restore and runtime identity tests. These fixtures never connect to the VPS; actual on-device passkey enrollment and independent cloud read are still required.
