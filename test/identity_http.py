"""Actual loopback HTTP tests over disposable PostgreSQL only.
The tiny browser-side confirmation bridge is a test surrogate, not production
BFF code. It intentionally never sends or prints captured authentication tokens.
"""
import contextlib
import hashlib
import http.client
import http.server
import json
import pathlib
import subprocess
import sys
import threading
import time

import jsonschema

BACKEND_PORT = int(sys.argv[1])
MAILBOX = pathlib.Path(sys.argv[2])
HOST = "minimaltype-backend.invalid"
PREFIX = "/api/v1/auth/"
SCHEMAS = pathlib.Path("contracts/schemas")
PSQL = "/tmp/mt-toolchain/usr/lib/postgresql/17/bin/psql"
ADMIN = subprocess.check_output(["id", "-un"], text=True).strip()


def require(condition, label):
    if not condition:
        raise AssertionError(label)


def db_query(sql):
    result = subprocess.run(
        [PSQL, "-X", "-h", "127.0.0.1", "-p", "58717", "-U", ADMIN,
         "-d", "mt_genesis_lab", "-At", "-F", "|", "-v", "ON_ERROR_STOP=1",
         "-c", sql],
        capture_output=True, text=True, check=True,
    )
    return result.stdout.strip()


def counts():
    return db_query(
        "SELECT (SELECT count(*) FROM genesis.accounts),"
        "(SELECT count(*) FROM genesis.identities),"
        "(SELECT count(*) FROM genesis.auth_sessions),"
        "(SELECT count(*) FROM genesis.login_challenges WHERE used_at IS NOT NULL)"
    )


def mails():
    return [json.loads(line) for line in MAILBOX.read_text().splitlines()]


def request(port, method, path, body=None, headers=None, chunked=False):
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=5)) as client:
        client.request(method, path, body, headers or {}, encode_chunked=chunked)
        response = client.getresponse()
        return response.status, dict(response.getheaders()), response.read()


def private(method, path, body=None, headers=None, chunked=False):
    supplied = {"Host": HOST}
    if body is not None:
        supplied["Content-Type"] = "application/json"
    supplied.update(headers or {})
    return request(BACKEND_PORT, method, PREFIX + path, body, supplied, chunked)


def validate_schema(body, name):
    try:
        instance = json.loads(body)
        schema = json.loads((SCHEMAS / name).read_text())
        jsonschema.Draft202012Validator(schema, format_checker=jsonschema.FormatChecker()).validate(instance)
        return instance
    except Exception:
        raise AssertionError("response schema failed: " + name) from None


def error(response, status, code):
    actual, headers, body = response
    require(actual == status, "unexpected error status")
    require(headers.get("Cache-Control") == "no-store", "error cache policy")
    require("Access-Control-Allow-Origin" not in headers, "unexpected CORS permission")
    value = validate_schema(body, "error.json")
    require(value["error"] == code, "unexpected error code")
    require(value["retryable"] == (status in (429, 503)), "incorrect retry semantics")


def login(email):
    return private("POST", "login/request", json.dumps({"email": email}))


def redeem(token):
    return private("POST", "login/redeem", json.dumps({"token": token}))


class ConfirmationBridge(http.server.BaseHTTPRequestHandler):
    """Test-only browser-facing surrogate. No product BFF/session CSRF lifecycle."""
    def log_message(self, *_):
        pass

    def send_result(self, status, body=b"", cookie=None):
        self.send_response(status)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        if self.path != "/login/confirm":
            self.send_result(404)
            return
        self.send_result(200, b"<button>Confirm sign-in</button>")

    do_HEAD = do_GET

    def do_POST(self):
        expected_host = "127.0.0.1:" + str(self.server.server_port)
        if (self.path != "/login/confirm"
                or self.headers.get_all("Host") != [expected_host]
                or self.headers.get_all("Origin") != ["http://" + expected_host]
                or self.headers.get_all("Sec-Fetch-Site") != ["same-origin"]
                or self.headers.get_all("Content-Type") != ["application/json"]):
            self.send_result(403)
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.send_result(400)
            return
        if not 0 < size <= 4096:
            self.send_result(413)
            return
        response = private("POST", "login/redeem", self.rfile.read(size))
        if response[0] != 200:
            self.send_result(response[0])
            return
        grant = validate_schema(response[2], "login-token.json")
        cookie = "__Host-mt_cloud=" + grant["accessToken"] + "; Secure; HttpOnly; SameSite=Lax; Path=/"
        self.send_result(204, cookie=cookie)


def run():
    require(db_query("SELECT marker FROM public.lab_marker") == "GENESIS_SYNTHETIC_LAB_ONLY", "not lab DB")
    for _ in range(50):
        try:
            private("GET", "login/redeem")
            break
        except OSError:
            time.sleep(0.1)
    else:
        raise AssertionError("private server did not start")

    start = counts()
    # Valid known-legacy and unknown addresses take the same public request path.
    known = login("writer@example.invalid")
    unknown = login("synthetic-http@example.invalid")
    require(known[0] == unknown[0] == 202 and known[2] == unknown[2] == b"", "generic 202")
    require(len(mails()) == 2 and counts() == start, "request created account or failed delivery")
    for response in (known, unknown):
        require(response[1].get("Cache-Control") == "no-store", "request cache policy")
    print("PASS generic 202 with synthetic capture; no unverified account/session")

    captured = mails()[0]["token"]
    invalids = [
        b'{"email":"x@example.invalid","email":"y@example.invalid"}',
        b'{"email":"x@example.invalid","e\\u006dail":"y@example.invalid"}',
        b'{"email":["x@example.invalid"]}', b'{"email":"x@example.invalid","ownerId":"x"}',
        b'{"email":"x@example.invalid"} trailing', b'{"email":"bad"}', b'{"email":"\xff"}',
    ]
    for body in invalids:
        error(private("POST", "login/request", body), 400, "validation_error")
    error(private("POST", "login/request", b"x" * 4097), 413, "text_too_large")
    error(private("POST", "login/request", iter([b"x" * 2048, b"x" * 2048, b"x"]), chunked=True),
          413, "text_too_large")
    error(private("POST", "login/request", b'{"email":"x@example.invalid"}',
                  {"Content-Type": "text/plain"}), 400, "validation_error")
    require(counts() == start and len(mails()) == 2, "invalid body caused effects")
    print("PASS strict JSON, duplicate escaped keys, encoding, fixed and chunked size caps")

    # Direct browser and spoofed proxy requests may not hit the private API.
    for header in ({"Origin": "https://evil.invalid"}, {"Origin": "http://minimaltype-backend.invalid"},
                   {"Host": "evil.invalid"}, {"X-Forwarded-For": "127.0.0.1"},
                   {"Forwarded": "for=127.0.0.1"}, {"Cookie": "x=y"},
                   {"Sec-Fetch-Site": "same-origin"}):
        error(private("POST", "login/redeem", json.dumps({"token": captured}), header), 403, "forbidden")
    error(private("POST", "login/redeem?token=redacted", b'{}'), 400, "validation_error")
    require(counts() == start, "private boundary denied after mutation")
    print("PASS private direct-browser/forwarded-header/query denials and no CORS")

    # GET and HEAD navigation, including mail scanners, cannot spend a token.
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), ConfirmationBridge) as bridge:
        worker = threading.Thread(target=bridge.serve_forever, daemon=True)
        worker.start()
        try:
            browser_port = bridge.server_port
            for _ in range(3):
                for method in ("GET", "HEAD"):
                    result = request(browser_port, method, "/login/confirm")
                    require(result[0] == 200 and "Set-Cookie" not in result[1], "scanner response")
                    require(result[1].get("Cache-Control") == "no-store", "scanner cache")
                require(private("GET", "login/redeem")[0] == 405, "redeem GET must not exist")
                require(private("HEAD", "login/redeem")[0] == 405, "redeem HEAD must not exist")
            require(counts() == start, "scanner created identity or consumed challenge")
            payload = json.dumps({"token": captured})
            denied = request(browser_port, "POST", "/login/confirm", payload,
                             {"Origin": "https://evil.invalid", "Sec-Fetch-Site": "cross-site",
                              "Content-Type": "application/json"})
            require(denied[0] == 403 and counts() == start, "cross-origin browser confirmation")
            origin = "http://127.0.0.1:" + str(browser_port)
            headers = {"Origin": origin, "Sec-Fetch-Site": "same-origin", "Content-Type": "application/json"}
            confirmed = request(browser_port, "POST", "/login/confirm", payload, headers)
            require(confirmed[0] == 204 and confirmed[2] == b"", "confirmation")
            cookie = confirmed[1].get("Set-Cookie", "")
            require(cookie.startswith("__Host-mt_cloud=") and
                    cookie.endswith("; Secure; HttpOnly; SameSite=Lax; Path=/"), "cookie attributes")
            access_token = cookie.split(";", 1)[0].split("=", 1)[1]
            replay = request(browser_port, "POST", "/login/confirm", payload, headers)
            require(replay[0] == 401 and "Set-Cookie" not in replay[1], "replayed browser confirmation")
        finally:
            bridge.shutdown()
            worker.join(timeout=5)
    after = tuple(map(int, counts().split("|")))
    initial = tuple(map(int, start.split("|")))
    require(after == tuple(value + 1 for value in initial), "exactly one verified identity/session")
    print("PASS scanner GET/HEAD and cross-origin denial; explicit same-origin test BFF confirmation once")

    # Successful private redeem matches the real contract; separate accounts.
    second = redeem(mails()[1]["token"])
    require(second[0] == 200 and second[1].get("Cache-Control") == "no-store", "private redeem")
    second_grant = validate_schema(second[2], "login-token.json")
    require(second_grant["accessToken"] != access_token, "independent credentials")
    # Regression: v1 expiresAt must match the effective non-renewable
    # credential deadline, not the longer (inaccessible) proposal.
    token_digest = hashlib.sha256(second_grant["accessToken"].encode()).hexdigest()
    lifetime = db_query("SELECT extract(epoch FROM expires_at - last_seen_at)::bigint "
                        "FROM genesis.auth_sessions WHERE token_hash=decode('" + token_digest + "','hex')")
    require(lifetime == "604800", "effective credential lifetime differs from issued deadline: " + lifetime + " seconds")
    require(db_query("SELECT (created_at=last_seen_at AND expires_at-created_at=interval '168 hours')::text "
                     "FROM genesis.auth_sessions WHERE token_hash=decode('" + token_digest + "','hex')") == "true",
            "stored issuance instant and absolute deadline differ")
    stored_deadline = db_query("SELECT to_char(expires_at AT TIME ZONE 'UTC', "
                               "'YYYY-MM-DD\"T\"HH24:MI:SS.MS\"Z\"') FROM genesis.auth_sessions "
                               "WHERE token_hash=decode('" + token_digest + "','hex')")
    require(second_grant["expiresAt"] == stored_deadline, "wire and stored deadlines differ")
    # Real explicit reauthentication after expiry, no implicit extension.
    require(login("fixed-deadline@example.invalid")[0] == 202, "fixed deadline challenge")
    first = redeem(mails()[-1]["token"])
    require(first[0] == 200, "fixed deadline grant")
    first_grant = validate_schema(first[2], "login-token.json")
    first_digest = hashlib.sha256(first_grant["accessToken"].encode()).hexdigest()
    db_query("UPDATE genesis.auth_sessions SET expires_at=clock_timestamp()-interval '1 second' "
             "WHERE token_hash=decode('" + first_digest + "','hex')")
    error(private("POST", "logout", b"", {"Authorization": "Bearer " + first_grant["accessToken"]}),
          401, "unauthenticated")
    require(login("fixed-deadline@example.invalid")[0] == 202, "explicit re-authentication")
    reauthenticated = redeem(mails()[-1]["token"])
    require(reauthenticated[0] == 200, "new valid grant")
    new_grant = validate_schema(reauthenticated[2], "login-token.json")
    require(new_grant["accountId"] == first_grant["accountId"] and
            new_grant["accessToken"] != first_grant["accessToken"], "renewal must issue independent credential")
    error(private("POST", "logout", b"", {"Authorization": "Bearer " + first_grant["accessToken"]}),
          401, "unauthenticated")
    print("PASS exact wire/stored seven-day deadline, expiry requires renewed explicit verification")

    require(second_grant["accountId"] != "fba009a3-bdc3-4675-8217-61c259bca6ee", "no legacy merge")
    error(redeem(mails()[1]["token"]), 401, "unauthenticated")
    error(redeem("Z" * 64), 401, "unauthenticated")
    error(redeem("not a token"), 400, "validation_error")
    # Exercise actual expiry without exposing a raw token to the SQL process.
    require(login("expired-http@example.invalid")[0] == 202, "expired challenge issuance")
    expired = mails()[-1]["token"]
    digest = hashlib.sha256(expired.encode()).hexdigest()
    db_query("UPDATE genesis.login_challenges SET expires_at=clock_timestamp()-interval '1 second' "
             "WHERE challenge_hash=decode('" + digest + "','hex')")
    before_expired = counts()
    error(redeem(expired), 401, "unauthenticated")
    require(counts() == before_expired, "expired redeem created identity/session")
    print("PASS real private grant schema, expired/unknown/replayed token rejection")

    # A provider failure is sanitized. No plaintext/private diagnostic is returned.
    before_failure = counts()
    response = login("delivery-failure@example.invalid")
    error(response, 503, "temporarily_unavailable")
    require(b"synthetic delivery error" not in response[2] and counts() == before_failure,
            "delivery failure leaked or created account")
    # Delivery occurs after the admission commit. Failed attempts must still
    # consume the address budget; never automatically roll back the throttle.
    capture_before_failed_retries = len(mails())
    for _ in range(4):
        error(login("delivery-failure@example.invalid"), 503, "temporarily_unavailable")
    require(login("delivery-failure@example.invalid")[0] == 202 and
            len(mails()) == capture_before_failed_retries and counts() == before_failure,
            "failed delivery incorrectly refunded rate allowance")
    print("PASS failed delivery attempts retain rate-limit budget")
    # Actual independent requests: hold the synthetic callback after commit,
    # verify the single connection slot rejects rather than queues, release it.
    start_mail_count = len(mails())
    held_result = []
    worker = threading.Thread(target=lambda: held_result.append(login("hold@example.invalid")), daemon=True)
    worker.start()
    try:
        for _ in range(150):
            if len(mails()) > start_mail_count:
                break
            time.sleep(0.02)
        else:
            raise AssertionError("synthetic delivery hold did not start")
        error(login("busy@example.invalid"), 503, "temporarily_unavailable")
    finally:
        pathlib.Path(str(MAILBOX) + ".release").touch()
        worker.join(timeout=5)
    require(len(held_result) == 1 and held_result[0][0] == 202, "held request not restored")
    require(login("busy@example.invalid")[0] == 202, "slot not reusable")
    print("PASS sanitized delivery failure and bounded busy-connection rejection/recovery")

    # A sixth same-address request remains indistinguishable and not delivered.
    require(login("writer@example.invalid")[0] == 202, "verified known generic response")
    before = len(mails())
    for _ in range(5):
        require(login("synthetic-http@example.invalid")[0] == 202, "rate-limited generic response")
    require(len(mails()) == before + 4, "rate cap did not hold")
    error(private("POST", "logout", b""), 401, "unauthenticated")
    require(private("POST", "logout", b"", {"Authorization": "Bearer " + access_token})[0] == 204,
            "logout failed")
    error(private("POST", "logout", b"", {"Authorization": "Bearer " + access_token}),
          401, "unauthenticated")
    require(private("POST", "logout", b"", {"Authorization": "Bearer " + second_grant["accessToken"]})[0] == 204,
            "second account unexpectedly revoked")
    print("PASS generic throttling and individually revoked independent bearer sessions")


if __name__ == "__main__":
    run()
