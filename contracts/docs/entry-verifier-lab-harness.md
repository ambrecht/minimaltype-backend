# Reusable isolated verifier integration harness (cycle023, test only)

No production runtime/server, deployed frontend, actual user account or real credential is provisioned. The explicit local child is trusted test code, **not an OS sandbox**: it receives the synthetic verifier service key and could forge trusted result calls, so report kind is not signature proof by itself. Independent actual WebAuthn tests in a separate fresh frontend checkout are a separate required gate.

## Exact startup

Use a **separate clean checkout on the same local/cloud computer** of the verified backend development commit. Check out the exact approved SHA and verify the machine-readable contract SHA:

    git rev-parse HEAD
    git status --porcelain
    (cd contracts && sha256sum --strict -c internal-production-entry-v1.sha256)
    ./scripts/provision-lab.sh

Current internal DTO schema SHA-256:
db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791

With the exact approved harness source SHA (not a moving branch or dirty worktree), the bundled **transport-only** smoke command is:

    ./scripts/run-entry-verifier-lab.sh \
      --expected-commit <exact-verified-backend-sha> \
      --expected-contract-sha db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791 \
      -- python3 test/entry-verifier-harness-smoke.py

The locked GHC9.10.3 toolchain uses provision-stack.sh then the leading --target-stack flag. The child for actual verification can instead be an explicitly selected trusted local executable or interpreter with an absolute path to the fresh isolated frontend test driver. No eval or shell command interpolation by harness. If needed, that driver sets its own frontend working directory explicitly; the harness starts in backend repo. The child and browser test server must run on the same machine as the dynamic loopback endpoint. Never forward the descriptor to a remote server or browser.

Harness checks exact HEAD + clean tracked/untracked tree and exact schema SHA, canonical ordered SQL manifest/historical copy. Fresh private mktemp cluster, actual dynamic PostgreSQL 127.0.0.1 listener identity with existing bounded collision retry, explicit loopback-only SCRAM entry and independent bearer login (no raw/helper/archive/legacy membership); admin also requires independently generated SCRAM password, no TCP trust even loopback. Harness built before starting cluster/issuing 15-minute synthetic grants, child bounded 10 minutes. Exact nonce marker, DB name/role/loopback and cluster data directory guarded. Test-only Haskell harness executable binds IPv4 loopback ephemeral socket; fixed isolated Host, current scoped entry transport. Never a deployable service. No ambient DB URL/production/service credentials read. Temporary synthetic memberships revoked/dropped and actual cluster stopped/own marked directory removed at teardown; no production action.

## Descriptor / driver interface

The controlled child receives two environment variables only for this fixture (besides the restricted toolchain PATH/HOME/LANG/TZ/CI/NODE_ENV/PYTHONDONTWRITEBYTECODE environment):

- MT_ENTRY_VERIFIER_DESCRIPTOR: path to private owned mode0600 JSON created exclusively inside private mode0700 temporary state.
- MT_ENTRY_VERIFIER_REPORT: path to precreated empty mode0600 private report, write only the exact report format below.

The descriptor exact root keys:

    {
      "kind": "synthetic-entry-verifier-harness-v1",
      "backendCommit": "<exact backend commit>",
      "contractSha256": "<exact machine DTO SHA>",
      "contractPath": "<absolute local schema file path>",
      "entryUrl": "http://127.0.0.1:<dynamic>",
      "entryHost": "minimaltype-prod-entry.invalid",
      "entryKeyId": "verifier-lab-entry",
      "entryKey": "<independent random 256-bit lowercase hex server-only key>",
      "syntheticBrowserRpId": "localhost",
      "fixtures": [
        {"ownerId":"00000000-0000-4000-8000-000000003001","userHandle":"<random canonical32>","onboardingGrant":"<random canonical48>"},
        {"ownerId":"00000000-0000-4000-8000-000000003002","userHandle":"<different random canonical32>","onboardingGrant":"<different random canonical48>"}
      ]
    }

Every invocation has fresh synthetic owners' opaque handles, preauthorized one-use grant secrets and separate entry key. Only grant digests are stored in SQL. Owner IDs are expected-response test assertions, **not request owner selectors**. Credentials, service key, grant, token, marker nonce, DB password/port are not logged or artifacts; entry key and grants remain server-only descriptor contents. Separate bearer-role SCRAM credentials and admin access never passed to child.

Use the exact entry authority URL and Host from descriptor, no redirects or arbitrary target. Key headers X-MinimalType-Production-Entry-Key-Id and X-MinimalType-Production-Entry-Key; exact JSON DTOs [machine schema](../internal-production-entry-v1.schema.json) and [transport contract](production-entry-transport.md). Do not forward browser Origin/Cookie/Authorization to entry. Actual frontend virtual-browser test uses localhost synthetic RP and exact actual same-origin browser server origin; BFF must check Origin/CSRF, independently random 32-byte browser binding, verify real authenticator response with pinned library, exact challenge/RP/origin/required UV/signature, canonical credential ID/rawId and discoverable userHandle, signed BE/BS/counter CAS. Browser receives only safe status and appropriately protected HttpOnly host-only session cookie, never entry key, onboarding grant from descriptor, raw upstream bearer in JavaScript, or fabricated verified-result authority.

Child is bounded to 10min and at most 2 MiB captured private stdout/stderr (never echoed/attached; removed with fixture), without applying a file-size cap to Chromium/browser profiles. Driver must not print raw keys/grants/handles/bearers even to private output. On exit zero, write exact JSON report:

    {"kind":"transport-smoke"|"webauthn-virtual","registeredOwners":2,"committedGrants":4,"positiveChecks":10,"negativeChecks":9,"bearers":[{"ownerId":"<expected synthetic owner UUID>","sha256":"<64 lowercase hex SHA256 of canonical UTF8 returned bearer>"}]}

Both owners must actually register and authenticate (at least two committed grants per owner); transport-smoke requires exactly 4 grants, 10 positive and 9 negative checks. Virtual-driver challenge counts may differ; actual report must include every distinct newly committed grant exactly once, expected synthetic owner only, no raw token/key. Report remains private and removed; safe summary stdout has only kind and counts, never digest values. Valid failures don't call complete when WebAuthn verification fails; trusted synthetic backend replay probe may submit the prior verified result and must be denied. Every listed grant still live at teardown for independent actual narrow bearer digest lookup (no logout/revoke in this slice). No extra credential/token/marker/consumed ticket; harness independently verifies exact synthetic owner/handle/grant and credential/session/marker/consumption counts, no extra rows/legacy/Alpha/archives, matching digest→owner and separate restricted bearer lookup. "webauthn-virtual" is driver-reported test kind, not independent proof of signature by harness. Real frontend verifier code/virtual authenticator tests themselves must be reviewed/verified; actual physical device and hosted TLS/security acceptance remain separate.

Exit status nonzero if source/schema mismatch, setup/guard/driver/report/evidence/cleanup fails. Actual negative startup probes reject invalid marker, wrong nonce and wrong entry SCRAM password without listener. Wrong source/schema/dirty worktree and real failed-child cleanup regression can be invoked via scripts/test-entry-verifier-harness-guards.sh [--target-stack] <exact backend SHA> <schema SHA>. No raw child/server/DB diagnostic exposed; only sanitized failure. Successful safe summary, independent committed-state proof, zero temporary production membership, actual listener/cluster shutdown and private fixture removal are required, not just child exit zero. No real data, no production deployment or runtime binding.
