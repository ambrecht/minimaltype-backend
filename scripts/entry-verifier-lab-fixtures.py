"""Private test-only descriptor/provision/evidence helper.

No network, no production data/config. Raw synthetic grants/passwords/key
never printed except private SQL stdin where the role password and handle
are needed; onboarding grant only its digest enters SQL.
"""
import base64
import hashlib
import json
import os
import pathlib
import re
import secrets
import stat
import sys

MARKER = "GENESIS_SYNTHETIC_ENTRY_VERIFIER_ONLY"
OWNERS = ["00000000-0000-4000-8000-000000003001", "00000000-0000-4000-8000-000000003002"]


def require(condition):
    if not condition:
        raise RuntimeError("invalid isolated verifier fixture/evidence")


def private_read(root, name, maximum=8192):
    path = root / name
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as file:
        info = os.fstat(file.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and stat.S_IMODE(info.st_mode) == 0o600 and info.st_size <= maximum)
        return file.read(maximum + 1)


def private_create(root, name, data):
    fd = os.open(root / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as file:
        file.write(data)


def text(root, name):
    return private_read(root, name).decode().rstrip("\n")


def b64(raw):
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def decode(value):
    return base64.urlsafe_b64decode(value + "=" * ((4 - len(value) % 4) % 4))


def generate(root):
    for name in ("admin.password", "entry.password", "bearer.password", "entry.key", "nonce"):
        private_create(root, name, (secrets.token_hex(32) + "\n").encode())
    fixtures = [{"ownerId": owner, "userHandle": b64(secrets.token_bytes(32)), "onboardingGrant": b64(secrets.token_bytes(48))} for owner in OWNERS]
    private_create(root, "fixtures.json", json.dumps(fixtures).encode())
    private_create(root, "report.json", b"")


def fixture_sql(root):
    nonce, entry_password, bearer_password = (text(root, name) for name in ("nonce", "entry.password", "bearer.password"))
    require(all(re.fullmatch(r"[a-f0-9]{64}", item) for item in (nonce, entry_password, bearer_password)))
    fixtures = json.loads(private_read(root, "fixtures.json"))
    require([obj["ownerId"] for obj in fixtures] == OWNERS)
    sql = f"""BEGIN;
CREATE TABLE public.verifier_lab_marker(marker text PRIMARY KEY,nonce text NOT NULL);
INSERT INTO public.verifier_lab_marker VALUES('{MARKER}','{nonce}');
REVOKE ALL ON public.verifier_lab_marker FROM PUBLIC;
CREATE ROLE mt_entry_verifier LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '{entry_password}';
CREATE ROLE mt_entry_verifier_bearer LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '{bearer_password}';
GRANT genesis_prod_entry_api TO mt_entry_verifier WITH INHERIT TRUE,SET FALSE;
GRANT genesis_prod_bearer_api TO mt_entry_verifier_bearer WITH INHERIT TRUE,SET FALSE;
GRANT SELECT ON public.verifier_lab_marker TO mt_entry_verifier,mt_entry_verifier_bearer;
"""
    for fixture in fixtures:
        owner = fixture["ownerId"]
        handle = decode(fixture["userHandle"])
        grant = fixture["onboardingGrant"]
        require(len(handle) == 32 and re.fullmatch(r"[A-Za-z0-9_-]{64}", grant))
        digest = hashlib.sha256(grant.encode()).hexdigest()
        sql += f"""INSERT INTO genesis.accounts(owner_id) VALUES('{owner}');
INSERT INTO genesis.prod_user_handles(owner_id,user_handle) VALUES('{owner}',decode('{handle.hex()}','hex'));
INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
VALUES('{owner}',decode('{digest}','hex'),statement_timestamp(),statement_timestamp()+interval '15 minutes');
"""
    sql += "COMMIT;\n"
    # Private file and redirected SQL stdin, not human logs.
    private_create(root, "fixture.sql", sql.encode())


def descriptor(root, commit, schema_sha, schema_path):
    require(re.fullmatch(r"[a-f0-9]{40}", commit) and re.fullmatch(r"[a-f0-9]{64}", schema_sha))
    schema = pathlib.Path(schema_path).resolve()
    require(schema.is_file() and hashlib.sha256(schema.read_bytes()).hexdigest() == schema_sha)
    port = int(text(root, "http-port"))
    require(1024 <= port <= 65535)
    fixture = {
        "kind": "synthetic-entry-verifier-harness-v1",
        "backendCommit": commit,
        "contractSha256": schema_sha,
        "contractPath": str(schema),
        "entryUrl": f"http://127.0.0.1:{port}",
        "entryHost": "minimaltype-prod-entry.invalid",
        "entryKeyId": "verifier-lab-entry",
        "entryKey": text(root, "entry.key"),
        "syntheticBrowserRpId": "localhost",
        "fixtures": json.loads(private_read(root, "fixtures.json")),
    }
    private_create(root, "descriptor.json", json.dumps(fixture, separators=(",", ":")).encode())


def report_sql(root):
    report = json.loads(private_read(root, "report.json"))
    require(set(report) == {"kind", "registeredOwners", "committedGrants", "positiveChecks", "negativeChecks", "bearers"})
    require(report["kind"] in ("transport-smoke", "webauthn-virtual"))
    for name in ("registeredOwners", "committedGrants", "positiveChecks", "negativeChecks"):
        require(type(report[name]) is int and 0 <= report[name] <= 10000)
    require(report["registeredOwners"] == 2 and 4 <= report["committedGrants"] <= 50)
    if report["kind"] == "transport-smoke":
        require((report["committedGrants"], report["positiveChecks"], report["negativeChecks"]) == (4, 10, 9))
    require(report["positiveChecks"] > 0 and report["negativeChecks"] > 0 and isinstance(report["bearers"], list))
    require(len(report["bearers"]) == report["committedGrants"])
    evidence = []
    for row in report["bearers"]:
        require(isinstance(row, dict) and set(row) == {"ownerId", "sha256"})
        require(row["ownerId"] in OWNERS and isinstance(row["sha256"], str) and re.fullmatch(r"[a-f0-9]{64}", row["sha256"]))
        evidence.append((row["ownerId"], row["sha256"]))
    registered = {owner for owner, _ in evidence}
    require(registered == set(OWNERS) and len({digest for _, digest in evidence}) == len(evidence))
    owner_counts = {owner: sum(1 for observed, _ in evidence if observed == owner) for owner in OWNERS}
    require(all(count >= 2 for count in owner_counts.values()))
    if report["kind"] == "transport-smoke":
        require(all(count == 2 for count in owner_counts.values()))
    values = ",".join(f"('{owner}'::uuid,decode('{digest}','hex'))" for owner,digest in evidence)
    fixtures = json.loads(private_read(root, "fixtures.json"))
    owner_list = ",".join("'" + owner + "'::uuid" for owner in OWNERS)
    expected = report["registeredOwners"]
    count = report["committedGrants"]
    admin = f"""DO $$ BEGIN
IF (SELECT count(*) FROM genesis.accounts)<>2 OR EXISTS(SELECT 1 FROM genesis.accounts WHERE owner_id NOT IN ({owner_list}))
   OR (SELECT count(*) FROM genesis.prod_user_handles)<>2
   OR (SELECT count(*) FROM genesis.prod_credentials)<>{expected}
   OR (SELECT count(DISTINCT owner_id) FROM genesis.prod_credentials)<>{expected}
   OR (SELECT count(DISTINCT credential_id) FROM genesis.prod_credentials)<>{expected}
   OR (SELECT count(*) FROM genesis.prod_onboarding_grants)<>2
   OR (SELECT count(*) FROM genesis.auth_sessions)<>{count}
   OR (SELECT count(*) FROM genesis.prod_session_grants)<>{count}
   OR EXISTS(SELECT 1 FROM genesis.alpha_session_grants)
   OR EXISTS(SELECT 1 FROM genesis.originals)
   OR EXISTS(SELECT * FROM (VALUES {values}) expected(owner_id,token_hash)
            EXCEPT SELECT owner_id,token_hash FROM genesis.prod_session_grants)
   OR EXISTS(SELECT owner_id,token_hash FROM genesis.auth_sessions
            EXCEPT SELECT * FROM (VALUES {values}) expected(owner_id,token_hash))
   OR (SELECT count(*) FROM genesis.prod_ceremonies WHERE purpose='register-onboard' AND used_at IS NOT NULL AND attempt_count=1)<>{expected}
   OR (SELECT count(*) FROM genesis.prod_ceremonies WHERE purpose='authenticate' AND used_at IS NOT NULL AND attempt_count=1)<>{count-expected}
   OR (SELECT count(*) FROM genesis.prod_ceremonies WHERE used_at IS NOT NULL)<>{count}
THEN RAISE EXCEPTION 'synthetic verifier committed-state mismatch'; END IF;
"""
    for row in fixtures:
        owner = row["ownerId"]
        handle_hex = decode(row["userHandle"]).hex()
        digest = hashlib.sha256(row["onboardingGrant"].encode()).hexdigest()
        consumed = "true" if owner in registered else "false"
        admin += f"""IF NOT EXISTS(SELECT 1 FROM genesis.prod_user_handles WHERE owner_id='{owner}' AND user_handle=decode('{handle_hex}','hex'))
  OR NOT EXISTS(SELECT 1 FROM genesis.prod_onboarding_grants WHERE owner_id='{owner}' AND grant_hash=decode('{digest}','hex') AND (consumed_at IS NOT NULL)={consumed})
THEN RAISE EXCEPTION 'synthetic verifier fixture binding mismatch'; END IF;
IF (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='{owner}')<>1
   OR (SELECT count(*) FROM genesis.auth_sessions WHERE owner_id='{owner}')<>{owner_counts[owner]}
   OR (SELECT count(*) FROM genesis.prod_session_grants g JOIN genesis.prod_credentials c USING(owner_id,credential_id)
       WHERE g.owner_id='{owner}')<>{owner_counts[owner]}
   OR (SELECT count(*) FROM genesis.prod_ceremonies WHERE owner_id='{owner}' AND purpose='register-onboard' AND used_at IS NOT NULL AND attempt_count=1)<>1
THEN RAISE EXCEPTION 'synthetic verifier per-owner committed-state mismatch'; END IF;
"""
    admin += "END $$;\n"
    bearer = f"""DO $$ BEGIN
IF current_user<>'mt_entry_verifier_bearer' OR current_database()<>'mt_genesis_entry_verifier'
   OR host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1'
   OR (SELECT count(*) FROM public.verifier_lab_marker WHERE marker='{MARKER}' AND nonce='{text(root,"nonce")}')<>1
THEN RAISE EXCEPTION 'wrong synthetic bearer observer'; END IF;
"""
    for owner,digest in evidence:
        bearer += f"""IF NOT EXISTS(SELECT 1 FROM genesis.prod_authenticate_session(decode('{digest}','hex')) WHERE account_id='{owner}')
THEN RAISE EXCEPTION 'independent synthetic bearer lookup mismatch'; END IF;
"""
    bearer += "END $$;\n"
    private_create(root, "admin-verify.sql", admin.encode())
    private_create(root, "bearer-verify.sql", bearer.encode())
    summary = {k: report[k] for k in ("kind","registeredOwners","committedGrants","positiveChecks","negativeChecks")}
    private_create(root, "summary.json", json.dumps(summary, separators=(",", ":")).encode())


def main():
    operation, raw, *args = sys.argv[1:]
    root = pathlib.Path(raw)
    require(root.resolve() == root and root.parent == pathlib.Path("/tmp") and root.name.startswith("mt-entry-verifier.") and root.is_dir() and not root.is_symlink())
    info = root.stat()
    require(info.st_uid == os.getuid() and stat.S_IMODE(info.st_mode) == 0o700 and text(root, "marker") == MARKER)
    if operation == "generate" and not args:
        generate(root)
    elif operation == "fixture-sql" and not args:
        fixture_sql(root)
    elif operation == "descriptor" and len(args) == 3:
        descriptor(root, *args)
    elif operation == "report-sql" and not args:
        report_sql(root)
    else:
        raise RuntimeError("invalid isolated verifier helper operation")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # Never include arbitrary/invalid report contents or secrets in diagnostics.
        sys.exit("isolated verifier fixture/evidence rejected")
