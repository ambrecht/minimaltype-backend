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
import socket
import subprocess
import time
import uuid

SCRIPT = "scripts/mvp-lab.sh"
HOST = "minimaltype-backend.invalid"
INSTANCE_HEADER = "X-MVP-Lab-Instance"


def available_ports():
    # Keep both sockets reserved until two different local ports are chosen.
    with contextlib.closing(socket.socket()) as http, contextlib.closing(socket.socket()) as database:
        http.bind(("127.0.0.1", 0))
        database.bind(("127.0.0.1", 0))
        return str(http.getsockname()[1]), str(database.getsockname()[1])


def fresh_instance():
    http, database = available_ports()
    return dict(os.environ, MT_MVP_TEST_INSTANCE="test-" + str(uuid.uuid4()),
                MT_MVP_HTTP_PORT=http, MT_MVP_DB_PORT=database)


ENV = fresh_instance()
os.environ.update(ENV)
STATE = pathlib.Path(".mvp-lab-tests") / ENV["MT_MVP_TEST_INSTANCE"]


def state_of(env):
    return pathlib.Path(".mvp-lab-tests") / env["MT_MVP_TEST_INSTANCE"]


def identity_of(env):
    identity = (state_of(env) / "instance.id").read_text().strip()
    require(len(identity) == 64, "invalid instance identity")
    return identity


def require(condition, label):
    if not condition:
        raise AssertionError(label)


def send(method, path, body=None, grant=None, extra=None, env=ENV, verify_instance=True):
    identity = identity_of(env)
    headers = {"Host": HOST, INSTANCE_HEADER: identity}
    if grant is not None:
        headers.update({"Authorization": "Bearer " + grant["accessToken"], "X-Expected-Account": grant["accountId"]})
    if body is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(body, ensure_ascii=False).encode("utf-8")
    headers.update(extra or {})
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", int(env["MT_MVP_HTTP_PORT"]), timeout=7)) as connection:
        connection.request(method, path, body, headers)
        response = connection.getresponse()
        if verify_instance:
            require(response.getheader(INSTANCE_HEADER) == identity, "response from unrelated MVP instance")
        data = response.read()
        return response.status, json.loads(data) if data else None


@contextlib.contextmanager
def serve(env=ENV):
    # Keep both the service and DB in this actual local process environment.
    state = state_of(env)
    state.parent.mkdir(mode=0o700, exist_ok=True)
    with open(state.parent / (state.name + "-start.log"), "ab") as log:
        process = subprocess.Popen([SCRIPT, "serve"], env=env, stdout=log, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 70
            while time.monotonic() < deadline:
                if process.poll() is not None:
                    raise RuntimeError("MVP service exited during startup")
                try:
                    if send("GET", "/api/ready", env=env)[0] == 200:
                        break
                except (OSError, http.client.HTTPException, AssertionError):
                    pass
                time.sleep(0.2)
            else:
                raise RuntimeError("MVP readiness timeout")
            yield
        finally:
            try:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
                        raise RuntimeError("MVP graceful shutdown timeout")
                    require(process.returncode == 0, "MVP service did not exit gracefully")
            finally:
                # The lifecycle trap handles normal exits. Never leave a
                # synthetic PostgreSQL process behind after a test assertion.
                subprocess.run([SCRIPT, "stop-db"], env=env, check=True,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                require(not (state / "pgdata/postmaster.pid").exists(), "PostgreSQL process left running")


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
    time.sleep(0.2)
    with serve():
        status, restored = send("GET", "/api/v1/sessions/" + payload["sessionId"], grant=grant)
        require(status == 200 and restored["text"] == payload["text"] and
                restored["textSha256"] == receipt["textSha256"], "persistent restart lost original")
        require(send("POST", "/api/v1/sessions", payload, grant, idem) == (200, receipt), "receipt after restart")
        require(send("POST", "/api/v1/auth/logout", grant=grant)[0] == 204, "logout")
        require(send("GET", "/api/v1/account", grant=grant)[0] == 401, "revoked token")
        print("PASS controlled HTTP shutdown, full PostgreSQL stop/reopen, retained original and receipt, logout/revocation")


def operations_hardening():
    # Start two initializers against the same fresh state concurrently.
    simultaneous = fresh_instance()
    processes = [subprocess.Popen([SCRIPT, "init"], env=simultaneous,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                 for _ in range(2)]
    try:
        results = [(process, *process.communicate(timeout=70)) for process in processes]
        require(sorted(process.returncode for process, _, _ in results) == [0, 1],
                "concurrent initialization was not serialized")
        require(any("lifecycle already active" in error for _, _, error in results),
                "concurrent initialization did not fail before mutation")
    finally:
        for process in processes:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=15)
        subprocess.run([SCRIPT, "stop-db"], env=simultaneous, check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # A same-state second init never races migration on an active service.
    isolated = fresh_instance()
    with serve(isolated):
        competing = subprocess.run([SCRIPT, "init"], env=isolated, capture_output=True, text=True)
        require(competing.returncode != 0 and "lifecycle already active" in competing.stderr,
                "same-state migration lock missing")
        require(send("GET", "/api/ready", env=isolated)[0] == 200, "competing init affected owner")
        # A distinct actual instance runs in parallel on a different port pair.
        other = fresh_instance()
        with serve(other):
            require(identity_of(other) != identity_of(isolated), "shared instance discriminator")
            status, _ = send("POST", "/api/v1/auth/login/request", {"email": "writer@mvp.invalid"},
                             extra={INSTANCE_HEADER: identity_of(isolated)}, env=other, verify_instance=False)
            require(status == 403 and not (state_of(other) / "mailbox/writer.json").exists(),
                    "foreign request reached login delivery")
            require(send("GET", "/api/ready", env=other)[0] == 200, "independent second backend")
            require(send("GET", "/api/ready", env=isolated)[0] == 200, "independent first backend")
        # An occupied real HTTP port refuses startup, without taking down the
        # service occupying it or leaving the failed instance's PostgreSQL alive.
        conflict = fresh_instance()
        conflict["MT_MVP_HTTP_PORT"] = isolated["MT_MVP_HTTP_PORT"]
        result = subprocess.run([SCRIPT, "serve"], env=conflict, capture_output=True, timeout=70)
        require(result.returncode != 0, "occupied HTTP port accepted")
        require(not (state_of(conflict) / "pgdata/postmaster.pid").exists(), "failed bind leaked PostgreSQL")
        require(send("GET", "/api/ready", env=isolated)[0] == 200, "occupied port owner disrupted")
        database_conflict = fresh_instance()
        database_conflict["MT_MVP_DB_PORT"] = isolated["MT_MVP_DB_PORT"]
        result = subprocess.run([SCRIPT, "init"], env=database_conflict, capture_output=True, timeout=70)
        require(result.returncode != 0, "occupied database port accepted")
        require(not (state_of(database_conflict) / "pgdata/postmaster.pid").exists(),
                "database bind failure leaked PostgreSQL")
        require(send("GET", "/api/ready", env=isolated)[0] == 200, "database port owner disrupted")
    # Failure *inside* the caller's context still shuts down both processes.
    broken = fresh_instance()
    try:
        with serve(broken):
            raise ValueError("intentional synthetic assertion")
    except ValueError:
        pass
    require(not (state_of(broken) / "pgdata/postmaster.pid").exists(), "failed test leaked PostgreSQL")
    print("PASS concurrent initialization and migration lock, parallel isolated instances, rejected foreign login, occupied HTTP/DB ports, failure cleanup")


if __name__ == "__main__":
    run()
    operations_hardening()
