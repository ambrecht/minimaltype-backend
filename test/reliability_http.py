"""Loopback reliability tests. Fault injection is limited to disposable roles."""
import contextlib
import http.client
import json
import select
import socket
import subprocess
import threading
import time
import uuid

from archive_http import archive, archive_payload, count_originals, wire
from http_support import ADMIN, PSQL, db_query, error, request, require

HOST = "minimaltype-backend.invalid"


def probe(port, endpoint):
    return request(port, "GET", "/api/" + endpoint, headers={"Host": HOST})


def terminate_role_connection(role, name):
    # Literal, test-only role/application pair; not an arbitrary PID.
    require((role, name) in (("mt_auth", "mt_http_auth"), ("mt_app", "mt_http_archive")),
            "invalid synthetic role connection")
    killed = db_query("SELECT pg_terminate_backend(pid) FROM pg_stat_activity "
                      "WHERE datname='mt_genesis_lab' AND usename='" + role +
                      "' AND application_name='" + name + "'")
    require(killed == "t", "synthetic role connection was not terminated")


@contextlib.contextmanager
def locked_owner(account):
    account = str(uuid.UUID(account))
    with subprocess.Popen([PSQL, "-X", "-h", "127.0.0.1", "-p", "58717", "-U", ADMIN,
                           "-d", "mt_genesis_lab", "-Atq", "-v", "ON_ERROR_STOP=1"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True, bufsize=1) as process:
        try:
            process.stdin.write("BEGIN; SELECT owner_id FROM genesis.accounts WHERE owner_id='" +
                                account + "' FOR UPDATE;\n")
            process.stdin.flush()
            require(bool(select.select([process.stdout], [], [], 3)[0]), "owner lock acquisition timeout")
            require(process.stdout.readline().strip() == account, "wrong account lock")
            yield
        finally:
            process.stdin.write("ROLLBACK;\n\\q\n")
            process.stdin.flush()
            process.wait(timeout=5)


def run_reliability(port, grant):
    require(db_query("SELECT marker FROM public.lab_marker") == "GENESIS_SYNTHETIC_LAB_ONLY", "not lab DB")
    owner = str(uuid.UUID(grant["accountId"]))
    require(probe(port, "health")[0] == probe(port, "ready")[0] == 200, "initial readiness")
    # Disconnect the idle auth connection and forbid reconnection. Health
    # remains process-local; readiness must fail until role access returns.
    db_query("ALTER ROLE mt_auth NOLOGIN")
    try:
        terminate_role_connection("mt_auth", "mt_http_auth")
        error(probe(port, "ready"), 503, "temporarily_unavailable")
        error(probe(port, "ready"), 503, "temporarily_unavailable")
        require(probe(port, "health")[0] == 200, "liveness depends on database")
    finally:
        db_query("ALTER ROLE mt_auth LOGIN")
    require(probe(port, "ready")[0] == 200, "readiness did not reconnect")
    require(wire("GET", port, "account", grant)[0] == 200, "auth connection did not recover")
    print("PASS actual connection loss, unavailable-role readiness and controlled reconnect")

    # The archive suite expired the explicitly provisioned test entitlement.
    db_query("UPDATE genesis.entitlements SET valid_until=clock_timestamp()+interval '1 day' "
             "WHERE owner_id='" + owner + "' AND entitlement='cloud_sync'")
    blocked = archive_payload()
    with locked_owner(owner):
        started = time.monotonic()
        error(archive(port, grant, blocked), 503, "temporarily_unavailable")
        require(time.monotonic()-started < 3.5, "owner lock did not time out")
    require(count_originals(owner, blocked["sessionId"]) == "0", "lock timeout caused write")
    require(archive(port, grant, blocked)[0] == 201, "recovery after lock timeout")
    print("PASS actual owner-lock timeout, rollback and deliberate retry")
    delayed = archive_payload("11111111-1111-4111-8111-000000000998")
    started = time.monotonic()
    error(archive(port, grant, delayed), 503, "temporarily_unavailable")
    require(time.monotonic()-started < 5.5, "receipt statement was not cancelled by timeout")
    require(count_originals(owner, delayed["sessionId"]) == "0", "statement timeout left original")
    print("PASS actual statement timeout during receipt insert, atomic rollback")

    # Terminate only the named synthetic app connection while its archive
    # transaction is blocked on the owner lock. Do not retry server-side.
    interrupted = archive_payload()
    result = []
    with locked_owner(owner):
        worker = threading.Thread(target=lambda: result.append(archive(port, grant, interrupted)), daemon=True)
        worker.start()
        for _ in range(50):
            waiting = db_query("SELECT EXISTS(SELECT 1 FROM pg_stat_activity "
                               "WHERE datname='mt_genesis_lab' AND usename='mt_app' "
                               "AND application_name='mt_http_archive' AND wait_event_type='Lock')")
            if waiting == "t":
                break
            time.sleep(0.01)
        else:
            raise AssertionError("archive transaction did not wait for owner lock")
        terminate_role_connection("mt_app", "mt_http_archive")
        worker.join(timeout=5)
        require(len(result) == 1, "interrupted request did not resolve")
        error(result[0], 503, "temporarily_unavailable")
    require(count_originals(owner, interrupted["sessionId"]) == "0", "connection failure committed original")
    require(archive(port, grant, interrupted)[0] == 201, "explicit retry after connection failure")
    require(count_originals(owner, interrupted["sessionId"]) == "1", "retry duplicated original")
    print("PASS actual transaction connection termination, no silent replay, next request reconnects")

    # Four incomplete, allowed identity request bodies occupy the identity
    # lane. The fifth is denied before accumulating its payload; archive read
    # can still authenticate. All sockets are closed on every exit.
    with contextlib.ExitStack() as stack:
        for _ in range(4):
            client = stack.enter_context(contextlib.closing(socket.create_connection(("127.0.0.1", port), timeout=3)))
            client.sendall(b"POST /api/v1/auth/login/request HTTP/1.1\r\nHost: minimaltype-backend.invalid\r\nContent-Type: application/json\r\nContent-Length: 100\r\n\r\n{")
        time.sleep(0.12)
        full = request(port, "POST", "/api/v1/auth/login/request", b"{}",
                       {"Host": HOST, "Content-Type": "application/json"})
        error(full, 503, "temporarily_unavailable")
        require(wire("GET", port, "account", grant)[0] == 200, "identity body overload blocked account read")
    for _ in range(80):
        result = request(port, "POST", "/api/v1/auth/login/request", b"{}",
                         {"Host": HOST, "Content-Type": "application/json"})
        if result[0] == 400:
            break
        time.sleep(0.025)
    else:
        raise AssertionError("identity body lane did not release")
    print("PASS four admitted identity bodies, overload refused, independent account read and abort release")

    # Establish the accepted-socket cap with incomplete request headers.
    # An additional connection is rejected before request handling.
    with contextlib.ExitStack() as stack:
        for _ in range(16):
            peer = stack.enter_context(contextlib.closing(socket.create_connection(("127.0.0.1", port), timeout=3)))
            peer.sendall(b"GET /api/health HTTP/1.1\r\n")
        time.sleep(0.15)
        try:
            probe(port, "health")
        except (OSError, http.client.HTTPException):
            pass
        else:
            raise AssertionError("socket capacity exceeded")
    for _ in range(80):
        try:
            if probe(port, "health")[0] == 200:
                break
        except (OSError, http.client.HTTPException):
            pass
        time.sleep(0.025)
    else:
        raise AssertionError("socket admission did not recover")
    print("PASS bounded accepted sockets and capacity recovery")
