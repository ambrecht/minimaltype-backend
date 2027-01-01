# Private full-web stage — topology and release approval checklist

**Status:** preparation only, no host/ingress/DNS/TLS/real-user changes.
The actual backend stage package and independent native browser/BFF vertical
have passed separately. The optimized containerized Next+ingress+backend web
stack must still be exercised as one exact private staging deployment. This
is not a public release or a claim that the current Vercel UI-only test alias
contains this new backend.

## Exact artifact and network boundaries

Pin exact backend and frontend commits/CI/package hashes. Do not fetch a
floating branch or image at launch. At first verified integration, backend
a067ca0073583515bac57ca89b777a170d333c9d has all five backend CI jobs green
and actual browser frontend 1aa46a0 integrated against that exact SHA;
the next coherent backend 91017f7867bb4f340dd06a1901f4de3fbd7381ea CI/lifecycle
frontend acceptance is in progress. Choose only the exact accepted pair.

The existing backend Compose remains private:
- PostgreSQL 17.12 SCRAM on dedicated internal Docker network, database
  mt_genesis_production_stage, marker MINIMALTYPE_PRODUCTION_STAGE_ONLY,
  exact four restricted logins (archive, bearer, entry, derived search worker) and separate keys, no host DB port.
- The two Haskell ports bind **actual IPv4 loopback only** inside the backend
  network namespace: entry8790 and archive8791. Exact virtual Host and
  independent service keys; no forwarded identity/browser headers or
  public socket. No change to peer checks to make a deployment work.
- Next **server** sidecar shares that network namespace using
  `network_mode: service:backend`, starts optimized build on
  127.0.0.1:3000. No direct DB/login/admin/cursor secret mount; only its
  server-only entry/archive shared scope keys and separate BFF CSRF/ceremony
  secrets. Although network namespace is shared, PostgreSQL SCRAM and exact
  role permissions remain mandatory. Dedicated non-root user, read-only
  filesystem except explicit private temp, no unnecessary capabilities,
  no source/request debug exposure. Key files0400 dedicated UID; provide
  exact config to process privately, never image layers/command-line logs.
- Optional approved ingress sidecar shares the same namespace. Next must
  remain 127.0.0.1:3000. If Docker publishes *only host loopback* to an
  ingress container port, DNAT targets the namespace IP, so ingress binds
  its own dedicated namespace IP/0.0.0.0:3443 (not Haskell/Next). Publish
  only 127.0.0.1:<approved-stage-port>:3443, never DB/entry/archive ports.
  No public bind or DNS/certificate issuance without separate approval.
  Production reverse proxy topology must be reviewed with actual host.

## Server-only Next configuration

Use the frontend's exact reviewed production candidate configuration,
not Alpha or development fallback. Required server-only values:
`MT_PROD_CLOUD_ENABLED=1`, exact HTTPS TYPEWRITER_PUBLIC_ORIGIN and
RP/origin contract, entry URL http://127.0.0.1:8790 + exact entry key ID/key,
archive URL http://127.0.0.1:8791 + exact archive key ID/key, independent
high-entropy CSRF and ceremony secrets. Localhost test-only flag must not
be enabled for actual public hostname. Real user-facing TLS certificate
chain and exact origin must be validated; never ignore HTTPS errors or
allow arbitrary redirects. Use frontend's actual validated env names and
approved build/start process. No real secrets in compose YAML, git or CI.

Ingress must replace/validate its own trusted forwarding fields, exact host
and HTTPS protocol, reject hostile authority/forwarding headers and never
forward browser cookies/origin/forwarded metadata to internal Haskell
requests. Strict body/method/rate/connection caps, no public metrics or
database routes, no request body, manuscript, token, credential ID or query
cursor in logs. Auth/private archive no-store. Full account NDJSON (if in
accepted pair) uses bounded streaming/hard byte guard and separate longer
preparation/download deadline, not the existing small JSON response buffer;
verify all byte hashes/manifest before showing completion. Keep local WRITE
and offline drafts independent of all remote operations.

## Ordered human approval and stage acceptance

1. **Approve target stage location and private ingress identity.** Operator
   provides existing authorized host session or connection, exact stage
   origin/domain, whether same-host loopback stage or owner-controlled
   private TLS ingress. Read-only inspection of actual versions, resource
   budget, existing listener ownership, disk, Nginx/TLS readiness and
   container networks; no secret contents, manuscripts or real user data.
   This Dot has not verified current host access. No paid resources.
2. **Approve isolated stage resource/config creation.** Verify old live
   version/volumes untouched, exact five CI gates/pinned two-repo pair,
   independently tested encrypted recovery copy/role graph, private keys,
   host disk headroom and rollback. Create only fresh named stage project,
   stage marker and role-scoped credentials; no reuse of Alpha or real DB.
   Stage installer must fail closed on wrong DB/roles/marker; never
   auto-migrate or drop a real retained archive. Do not publish backend
   or database sockets.
3. **Prove exact optimized full-web stack before owner account.** Actual
   Chromium/Firefox/WebKit where supported against HTTPS private origin;
   correct RP/origin/UV/signature/CSRF, synthetic two independent
   accounts, WRITE local save and independent Cloud original receipt/read,
   offline/rejoin, logout/reload/relogin preserving local originals;
   cross-owner negative, second credential/list/targeted removal/last-key
   refusal/revoke-all, original exit and full account artifact (if included)
   independent download/hash. Redacted role-fault alert/ready recovery and
   exact old-runtime rollback. TLS cert chain validation, not dev bypass.
4. **Approve controlled owner pilot invitation explicitly.** Only after
   isolated verified stage, operator-only one-use invitation in private
   0600 file; no public signup, no old owner linking, no actual billing.
   Owner personally creates passkey on actual device, enrolls independent
   second credential, tests second device, verifies exact original readback,
   archive export and local texts. Recovery with lost-all-keys needs
   approved reviewed separate policy (second passkey first; optional
   pre-enrolled high-entropy one-use offline recovery code), not implicit
   email/UUID/operator reset. No real manuscript until authorized.
5. **Approve actual operational deployment separately.** Redacted monitoring
   collector and external alert receipt drill, independent owner-controlled
   encrypted offsite key/storage and whole-host loss RPO/RTO, actual host
   TLS/auth/physical/soak/user acceptance and account export/retention/
   recovery policy gates. No public activation automatically. Stage marker/
   roles are intentionally not a production database configuration; exact
   real production roles/config/migration procedure require separate review.
6. **Rollback** restrict ingress to stop new writes, preserve all original
   data/volumes/backups and local browser data. Revert only an exact
   compatible image/route config after approved migration compatibility;
   otherwise recover to a fresh isolated instance using verified independent
   encrypted copy, never overwrite/drop real archive. Recheck account
   identity/entitlements, exact originals/receipts/role graph and old
   frontend/backend pair. Owner authorizes production cutover only after
   explicit release gates, not just artifact existence.

No host, public preview alias, paid service, real user, production deployment
or destructive migration is authorized by this runbook.

## Entry abuse budget

Backend-only `prod_rate.key` is separate from entry/archive/cursor keys,
never mounted into Next or ingress. See [private rate contract](../../contracts/docs/internal-production-entry-rate-v1.md) for fixed stage budgets, generic429 and remaining actual verified-network/BFF abuse gates. No public ingress activation.
