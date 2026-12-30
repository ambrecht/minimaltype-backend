#!/usr/bin/env python3
"""Real hosted executable, isolated Postgres, trusted BFF test harness.

The credential representation here is synthetic; cryptographic WebAuthn
verification is tested at the independent BFF boundary, not by this harness.
Every stateful endpoint is exercised through actual HTTP.
"""
import hashlib
import http.client
import json
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import secrets
import signal
import subprocess
import sys
import time
import uuid

root = Path(sys.argv[1])
port = int(os.environ["MT_ALPHA_HTTP_PORT"])
backend_command = sys.argv[2:]
owner = str(uuid.uuid4())
foreign = str(uuid.uuid4())
bootstrap = secrets.token_hex(32)
foreign_token = secrets.token_urlsafe(48)
same_owner_legacy_token = secrets.token_urlsafe(48)
key = (root / "alpha_service.key").read_text().strip()
p = Path("/tmp/mt-toolchain/usr/lib/postgresql/17/bin/psql")


def sql(statement):
    result = subprocess.run(
        [str(p), "-X", "-qAt", "-h", "127.0.0.1", "-p",
         os.environ["MT_ALPHA_DB_PORT"], "-d", "mt_genesis_alpha", "-v", "ON_ERROR_STOP=1"],
        input=statement, text=True, capture_output=True, check=True,
    )
    return result.stdout.strip()


def request(method, path, body=None, token=None, account=None,
            expected=200, service=key, extra=None, raw=None):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=7)
    headers = {"Host": "api-alpha.ambrecht.de"}
    if service is not None:
        headers["X-MinimalType-Alpha-Key"] = service
    if token:
        headers["Authorization"] = "Bearer " + token
    if account:
        headers["X-Expected-Account"] = account
    if body is not None or raw is not None:
        headers["Content-Type"] = "application/json"
    if extra:
        headers.update(extra)
    wire = raw if raw is not None else (json.dumps(body, ensure_ascii=False).encode() if body is not None else None)
    try:
        connection.request(method, path, body=wire, headers=headers)
        response = connection.getresponse()
        data = response.read()
        statuses = (expected,) if isinstance(expected, int) else expected
        assert response.status in statuses, f"{method} {path}: expected {statuses}, observed {response.status}"
        assert response.getheader("Cache-Control") == "no-store"
        return json.loads(data) if data else None
    finally:
        connection.close()


def issue(purpose, enrollment=None, expected=201):
    challenge = secrets.token_urlsafe(32)
    payload = {"purpose": purpose, "challenge": challenge}
    if enrollment is not None:
        payload["bootstrapToken"] = enrollment
    request("POST", "/api/v1/alpha/challenge", payload, expected=expected)
    return challenge


def assertion(challenge, previous, next_count, expected=200):
    return request("POST", "/api/v1/alpha/authenticate", {
        "challenge": challenge, "credentialId": credential["id"],
        "previousCounter": previous, "newCounter": next_count
    }, expected=expected)


def start():
    process = subprocess.Popen(backend_command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(60):
        if process.poll() is not None:
            raise AssertionError("hosted backend startup failed")
        try:
            request("GET", "/api/ready")
            return process
        except (ConnectionError, OSError):
            time.sleep(.15)
    process.kill()
    process.wait()
    raise AssertionError("hosted backend readiness deadline")


def stop(process):
    process.send_signal(signal.SIGTERM)
    assert process.wait(timeout=10) == 0


def archive(token, text, expected=201):
    session, operation = str(uuid.uuid4()), str(uuid.uuid4())
    payload = {
        "sessionId": session, "operationId": operation, "schemaVersion": 1,
        "text": text, "startedAt": None, "completedAt": "2026-01-15T00:00:00.000Z",
    }
    receipt = request("POST", "/api/v1/sessions", payload, token, owner,
                      expected=expected, extra={"Idempotency-Key": operation})
    if expected == 201:
        original = request("GET", f"/api/v1/sessions/{session}", token=token, account=owner)
        assert original["text"] == text
        expected_hash = hashlib.sha256(text.encode()).hexdigest()
        assert original["textSha256"] == expected_hash
        repeated = request("POST", "/api/v1/sessions", payload, token, owner,
                           expected=200, extra={"Idempotency-Key": operation})
        assert repeated == receipt
    return session


# Synthetic, isolated accounts. Foreign bearer intentionally valid at ordinary
# identity boundary but not at the hosted authority.
sql(f"""
INSERT INTO genesis.accounts(owner_id) VALUES ('{owner}'), ('{foreign}');
INSERT INTO genesis.entitlements(owner_id, entitlement, valid_until)
VALUES ('{owner}', 'cloud_sync', clock_timestamp()+interval '1 day');
INSERT INTO genesis.alpha_owner(owner_id, bootstrap_hash, bootstrap_expires_at)
VALUES ('{owner}', sha256(convert_to('{bootstrap}', 'UTF8')), clock_timestamp()+interval '30 minutes');
INSERT INTO genesis.auth_sessions(token_hash, owner_id, family_id, expires_at, last_seen_at)
VALUES (sha256(convert_to('{foreign_token}','UTF8')), '{foreign}', gen_random_uuid(),
        clock_timestamp()+interval '1 hour', clock_timestamp()),
       (sha256(convert_to('{same_owner_legacy_token}','UTF8')), '{owner}', gen_random_uuid(),
        clock_timestamp()+interval '1 hour', clock_timestamp());
""")
# Raw table and old mail issuer are not capabilities of hosted login.
assert sql("""
SELECT NOT has_table_privilege('alpha_auth','genesis.alpha_owner','SELECT')
   AND NOT has_table_privilege('alpha_auth','genesis.auth_sessions','SELECT')
   AND NOT has_function_privilege('alpha_auth','genesis.issue_login_challenge(bytea,text,bytea,bytea)','EXECUTE')
   AND NOT has_function_privilege('alpha_auth','genesis.alpha_issue_session(uuid,bytea)','EXECUTE')
   AND NOT has_function_privilege('alpha_app','genesis.alpha_register_credential(bytea,bytea,text,text,bigint,text[],bytea)','EXECUTE');
""") == "t"

process = start()
try:
    request("GET", "/api/ready", service=None, expected=403)
    request("GET", "/api/v1/alpha/credentials", service="0"*64, expected=403)
    request("GET", "/api/v1/alpha/credentials", extra={"Origin": "https://fake.invalid"}, expected=403)
    request("GET", "/api/v1/alpha/credentials", extra={"Host": "wrong.invalid"}, expected=403)
    assert request("GET", "/api/v1/alpha/credentials") == {"ownerId": owner, "credentials": []}
    request("GET", "/api/v1/account", expected=401)
    request("GET", "/api/v1/account", token=foreign_token, expected=401)
    request("GET", "/api/v1/account", token=same_owner_legacy_token, expected=401)
    request("POST", "/api/v1/auth/login/request", {"email": "writer@mvp.invalid"}, expected=404)
    request("POST", "/api/v1/auth/login/redeem", {"token": foreign_token}, expected=404)
    print("PASS hosted service/owner boundaries, no magic-link routes or raw grants")

    issue("register", secrets.token_hex(32), expected=401)
    challenge = issue("register", bootstrap)
    credential = {"id": secrets.token_urlsafe(32), "publicKey": secrets.token_urlsafe(64),
                  "counter": 0, "transports": ["internal", "smart-card"]}
    duplicate = ('{"challenge":"'+challenge+'","bootstrapToken":"'+bootstrap+
                 '","credential":{"id":"a","id":"b","publicKey":"ab","counter":0,"transports":[]}}').encode()
    request("POST", "/api/v1/alpha/register", raw=duplicate, expected=400)
    registration = {"challenge": challenge, "bootstrapToken": bootstrap, "credential": credential}
    grant = request("POST", "/api/v1/alpha/register", registration)
    assert grant["accountId"] == owner and len(grant["accessToken"]) == 64
    token = grant["accessToken"]
    request("POST", "/api/v1/alpha/register", registration, expected=401)
    issue("register", bootstrap, expected=401)
    assert request("GET", "/api/v1/alpha/credentials")["credentials"] == [credential]
    assert sql("SELECT bootstrap_hash IS NULL FROM genesis.alpha_owner") == "t"
    assert request("GET", "/api/v1/account", token=token)["accountId"] == owner
    print("PASS one-use enrollment, strict nested DTO, retained owner credential")

    auth = issue("authenticate")
    zero_grant = assertion(auth, 0, 0)
    assertion(auth, 0, 0, expected=401)
    expired = issue("authenticate")
    sql(f"UPDATE genesis.alpha_challenges SET expires_at = clock_timestamp()-interval '1 second' WHERE challenge_hash=sha256(convert_to('{expired}','UTF8'));")
    assertion(expired, 0, 1, expected=401)
    first, second = issue("authenticate"), issue("authenticate")
    advanced = assertion(first, 0, 1)
    assertion(second, 0, 1, expected=401)
    assertion(second, 1, 0, expected=401)
    assert request("GET", "/api/v1/alpha/credentials")["credentials"][0]["counter"] == 1
    print("PASS expiry, zero-counter compatibility, replay and counter compare-and-swap")
    # Two real independent transactions serialize on the same owner and the
    # compare-and-swap counter. Exactly one successful grant may be persisted.
    race_challenges = [issue("authenticate"), issue("authenticate")]
    def concurrent_assert(challenge_value):
        return sql(f"""SET ROLE alpha_auth;
        SELECT count(*) FROM genesis.alpha_authenticate_credential(
          sha256(convert_to('{challenge_value}', 'UTF8')),
          '{credential["id"]}', 1, 2, sha256(convert_to('{secrets.token_urlsafe(48)}', 'UTF8')));""")
    with ThreadPoolExecutor(max_workers=2) as workers:
        outcomes = list(workers.map(concurrent_assert, race_challenges))
    assert sorted(outcomes) == ["0", "1"]
    print("PASS real concurrent counter CAS issues exactly one session")

    request("GET", "/api/v1/account", token=advanced["accessToken"], expected=200)
    request("GET", "/api/v1/sessions/" + str(uuid.uuid4()), token=token, account=foreign, expected=403)
    archive(token, "Exact synthetic manuscript.\r\nNUL \u0000 Unicode e\u0301 📝")
    archive(token, "x" * 2000000)
    archive(token, "y" * 2000000)
    # A header-only oversized request must be refused without consuming its body.
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=7)
    connection.request("POST", "/api/v1/sessions", headers={
        "Host": "api-alpha.ambrecht.de", "X-MinimalType-Alpha-Key": key,
        "Authorization": "Bearer " + token, "X-Expected-Account": owner,
        "Content-Type": "application/json", "Idempotency-Key": str(uuid.uuid4()),
        "Content-Length": "4200000",
    })
    oversized = connection.getresponse()
    assert oversized.status == 413
    oversized.read()
    connection.close()
    pages = 0
    sessions = []
    next_page = None
    while True:
        import urllib.parse
        path = "/api/v1/sync/snapshot"
        if next_page:
            path += "?page=" + urllib.parse.quote(next_page, safe="")
        page = request("GET", path, token=token, account=owner)
        assert len(json.dumps(page, ensure_ascii=False).encode()) < 3800000
        pages += 1
        sessions.extend(page["sessions"])
        next_page = page.get("nextPage")
        if not next_page:
            break
        assert pages < 10
    assert len(sessions) == 3 and pages >= 2
    sql(f"UPDATE genesis.entitlements SET valid_until=clock_timestamp()-interval '1 second' "
        f"WHERE owner_id='{owner}' AND entitlement='cloud_sync'")
    request("GET", "/api/v1/sync/snapshot", token=token, account=owner, expected=403)
    archive(token, "Denied expired write", expected=403)
    request("GET", "/api/v1/export/snapshot", token=token, account=foreign, expected=403)
    request("GET", "/api/v1/export/snapshot", account=owner, expected=401)
    request("GET", "/api/v1/export/snapshot", token=token, account=owner, service="0"*64, expected=403)
    exported = []
    next_page = None
    for _ in range(10):
        path = "/api/v1/export/snapshot"
        if next_page:
            path += "?page=" + urllib.parse.quote(next_page, safe="")
        export_page = request("GET", path, token=token, account=owner)
        assert len(json.dumps(export_page, ensure_ascii=False).encode()) < 3800000
        exported.extend(export_page["sessions"])
        next_page = export_page["nextPage"]
        if next_page is None:
            break
    assert next_page is None and exported == sessions
    for original in exported:
        assert hashlib.sha256(original["text"].encode("utf-8")).hexdigest() == original["textSha256"]
    request("GET", "/api/v1/sync/pull?cursor=" + urllib.parse.quote(export_page["resumeCursor"], safe=""),
            token=token, account=owner, expected=403)
    sql(f"UPDATE genesis.entitlements SET valid_until=clock_timestamp()+interval '1 day' "
        f"WHERE owner_id='{owner}' AND entitlement='cloud_sync'")
    print("PASS hosted complete owner export after entitlement expiry; upload and sync remain denied")
    request("POST", "/api/v1/auth/logout", token=zero_grant["accessToken"], account=owner, expected=204)
    request("GET", "/api/v1/account", token=zero_grant["accessToken"], expected=401)
    request("GET", "/api/v1/export/snapshot", token=zero_grant["accessToken"], account=owner, expected=401)
    print("PASS exact archive and independent hash, idempotency, hosted body/snapshot budgets, revocation")

    stop(process)
    process = start()
    assert request("GET", "/api/v1/alpha/credentials")["credentials"][0]["counter"] == 2
    request("GET", "/api/v1/account", token=token, expected=200)
    assert len(sql("SELECT session_id FROM genesis.originals").splitlines()) == 3
    print("PASS credential, token and archive persistence through clean restart")

    sql("UPDATE genesis.alpha_owner SET challenge_count=20, challenge_window_started_at=clock_timestamp()")
    issue("authenticate", expected=401)
    sql("UPDATE genesis.alpha_owner SET challenge_window_started_at=clock_timestamp()-interval '2 minutes'")
    issue("authenticate")
    print("PASS owner challenge rate-limit enforcement and reset")
    # Explicit offline recovery equivalent: block old ceremonies, replace the
    # registration secret, revoke previous sessions, preserve all originals.
    recovered_bootstrap = secrets.token_hex(32)
    sql(f"""BEGIN;
      SELECT owner_id FROM genesis.alpha_owner WHERE owner_id='{owner}' FOR UPDATE;
      SELECT owner_id FROM genesis.accounts WHERE owner_id='{owner}' FOR UPDATE;
      UPDATE genesis.auth_sessions SET revoked_at=clock_timestamp()
      WHERE owner_id='{owner}' AND revoked_at IS NULL;
      DELETE FROM genesis.alpha_challenges WHERE owner_id='{owner}';
      DELETE FROM genesis.alpha_credentials WHERE owner_id='{owner}';
      UPDATE genesis.alpha_owner SET bootstrap_hash=sha256(convert_to('{recovered_bootstrap}','UTF8')),
        bootstrap_expires_at=clock_timestamp()+interval '30 minutes', challenge_count=0,
        challenge_window_started_at=clock_timestamp()
      WHERE owner_id='{owner}';
      COMMIT;""")
    request("GET", "/api/v1/account", token=token, expected=401)
    issue("register", bootstrap, expected=401)
    replacement = issue("register", recovered_bootstrap)
    credential["id"] = secrets.token_urlsafe(32)
    recovered = request("POST", "/api/v1/alpha/register", {
        "challenge": replacement, "bootstrapToken": recovered_bootstrap, "credential": credential})
    assert recovered["accountId"] == owner
    assert len(sql("SELECT session_id FROM genesis.originals").splitlines()) == 3
    page = request("GET", "/api/v1/sync/snapshot", token=recovered["accessToken"], account=owner)
    assert page["accountId"] == owner and len(page["sessions"]) >= 1
    print("PASS explicit offline recovery and re-enrollment preserves owner/archive")
finally:
    if process.poll() is None:
        stop(process)
