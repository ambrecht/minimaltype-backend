"""Acceptance of the separate persistent MVP lab, never production.

Run from repository root with the pinned native toolchain. The test only
uses designated synthetic accounts, appends synthetic originals, and
restarts both local processes; it never resets or deletes an archive.
"""
import contextlib
import hashlib
import http.client
import json
import os
import pathlib
import subprocess
import time
import uuid

os.environ["MT_MVP_TEST_INSTANCE"] = "test-" + str(uuid.uuid4())
STATE = pathlib.Path(".mvp-lab-tests") / os.environ["MT_MVP_TEST_INSTANCE"]
SCRIPT = "scripts/mvp-lab.sh"
HOST = "minimaltype-backend.invalid"


def require(condition, label):
    if not condition:
        raise AssertionError(label)


def send(method, path, body=None, grant=None, extra=None):
    headers = {"Host": HOST}
    if grant is not None:
        headers.update({"Authorization": "Bearer " + grant["accessToken"], "X-Expected-Account": grant["accountId"]})
    if body is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(body, ensure_ascii=False).encode("utf-8")
    headers.update(extra or {})
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", 8788, timeout=7)) as connection:
        connection.request(method, path, body, headers)
        response = connection.getresponse()
        data = response.read()
        return response.status, json.loads(data) if data else None


@contextlib.contextmanager
def serve():
    # Keep both the service and DB in this actual local process environment.
    STATE.parent.mkdir(mode=0o700, exist_ok=True)
    with open(STATE.parent / (STATE.name + "-start.log"), "ab") as log:
        process = subprocess.Popen([SCRIPT, "serve"], stdout=log, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 70
            while time.monotonic() < deadline:
                if process.poll() is not None:
                    raise RuntimeError("MVP service exited during startup")
                try:
                    if send("GET", "/api/ready")[0] == 200:
                        break
                except (OSError, http.client.HTTPException):
                    pass
                time.sleep(0.2)
            else:
                raise RuntimeError("MVP readiness timeout")
            yield
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                    raise RuntimeError("MVP graceful shutdown timeout")
                require(process.returncode == 0, "MVP service did not exit gracefully")


def login(email):
    require(send("POST", "/api/v1/auth/login/request", {"email": email})[0] == 202, "synthetic login request")
    token = subprocess.check_output([SCRIPT, "mail", email.split("@")[0]], text=True).strip()
    require(len(token) == 64, "local synthetic delivery")
    status, grant = send("POST", "/api/v1/auth/login/redeem", {"token": token})
    require(status == 200, "explicit redemption")
    require(send("POST", "/api/v1/auth/login/redeem", {"token": token})[0] == 401, "challenge replay")
    return grant


def run():
    with serve():
        require(send("GET", "/api/health")[0] == 200, "health")
        require(send("GET", "/api/v1/account")[0] == 401, "anonymous archive connection")
        require(send("GET", "/api/v1/account", extra={"Origin": "https://evil.invalid"})[0] == 403,
                "direct origin denied")
        grant = login("writer@mvp.invalid")
        status, account = send("GET", "/api/v1/account", grant=grant)
        require(status == 200 and account["accountId"] == grant["accountId"], "verified identity")
        payload = {"schemaVersion": 1, "sessionId": str(uuid.uuid4()), "operationId": str(uuid.uuid4()),
                   "startedAt": None, "completedAt": "2026-12-29T13:24:00.000Z",
                   "text": "  MVP.\r\nÄ 🪶 \x00  "}
        idem = {"Idempotency-Key": payload["operationId"]}
        if "cloud_sync" not in account["entitlements"]:
            require(send("POST", "/api/v1/sessions", payload, grant, idem)[0] == 403, "implicit entitlement")
        subprocess.run([SCRIPT, "grant", "writer@mvp.invalid"], check=True)
        status, receipt = send("POST", "/api/v1/sessions", payload, grant, idem)
        require(status == 201 and receipt["textSha256"] == hashlib.sha256(payload["text"].encode()).hexdigest(),
                "exact original archive")
        require(send("POST", "/api/v1/sessions", payload, grant, idem) == (200, receipt), "idempotent retry")
        status, original = send("GET", "/api/v1/sessions/" + payload["sessionId"], grant=grant)
        require(status == 200 and original["text"] == payload["text"], "independent original")
        status, page = send("GET", "/api/v1/sync/snapshot", grant=grant)
        require(status == 200 and any(item["sessionId"] == payload["sessionId"] for item in page["sessions"]),
                "owner archive overview")
        foreign = login("second@mvp.invalid")
        require(send("GET", "/api/v1/sessions/" + payload["sessionId"], grant=foreign)[0] == 404, "foreign original")
        print("PASS isolated service and synthetic login, explicit entitlement, exact archived original, replay, owner isolation")
    subprocess.run([SCRIPT, "stop-db"], check=True)
    time.sleep(0.2)
    with serve():
        status, restored = send("GET", "/api/v1/sessions/" + payload["sessionId"], grant=grant)
        require(status == 200 and restored["text"] == payload["text"] and
                restored["textSha256"] == receipt["textSha256"], "persistent restart lost original")
        require(send("POST", "/api/v1/sessions", payload, grant, idem) == (200, receipt), "receipt after restart")
        require(send("POST", "/api/v1/auth/logout", grant=grant)[0] == 204, "logout")
        require(send("GET", "/api/v1/account", grant=grant)[0] == 401, "revoked token")
        print("PASS controlled HTTP shutdown, full PostgreSQL stop/reopen, retained original and receipt, logout/revocation")
    subprocess.run([SCRIPT, "stop-db"], check=True)


if __name__ == "__main__":
    run()
