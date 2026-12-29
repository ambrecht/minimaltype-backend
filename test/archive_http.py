"""Private archive HTTP acceptance cases. All identities and texts are synthetic."""
import contextlib
import hashlib
import http.client
import json
import select
import socket
import time
import uuid

from http_support import db_query, error, request, require, validate_schema


def wire(method, port, path, grant=None, body=None, expected=None, operation=None, extra=None, chunked=False):
    headers = {"Host": "minimaltype-backend.invalid"}
    if grant is not None:
        headers["Authorization"] = "Bearer " + grant["accessToken"]
    if body is not None:
        headers["Content-Type"] = "application/json"
    if expected is not None:
        headers["X-Expected-Account"] = expected
    if operation is not None:
        headers["Idempotency-Key"] = operation
    headers.update(extra or {})
    return request(port, method, "/api/v1/" + path, body, headers, chunked)


def archive_payload(operation=None):
    return {
        "sessionId": str(uuid.uuid4()),
        "operationId": operation or str(uuid.uuid4()),
        "schemaVersion": 1,
        "text": "  Berlin.\r\n\nPersisch: عشق\nA\u0308 🪶 \x00  ",
        "startedAt": None,
        "completedAt": "2026-12-29T13:24:00.000Z",
    }


def encode(payload):
    return json.dumps(payload, ensure_ascii=False).encode("utf-8")


def archive(port, grant, payload, expected=None, operation=None):
    return wire("POST", port, "sessions", grant, encode(payload),
                expected or grant["accountId"], operation or payload["operationId"])


def load(port, grant, session_id, expected=None):
    return wire("GET", port, "sessions/" + session_id, grant,
                expected=expected or grant["accountId"])


def explicit_entitlement(account):
    account = str(uuid.UUID(account))
    db_query("INSERT INTO genesis.entitlements(owner_id, entitlement, valid_until) "
             "VALUES ('" + account + "','cloud_sync',clock_timestamp()+interval '1 day')")


def account_summary(port, grant):
    response = wire("GET", port, "account", grant)
    require(response[0] == 200 and response[1].get("Cache-Control") == "no-store", "account summary transport")
    result = validate_schema(response[2], "account.json")
    require(result["accountId"] == grant["accountId"] and
            result["sessionExpiresAt"] == grant["expiresAt"], "account identity/deadline")
    return result


def verify_original(port, grant, payload, expected_receipt):
    response = load(port, grant, payload["sessionId"])
    require(response[0] == 200 and response[1].get("Cache-Control") == "no-store", "exact session read")
    session = validate_schema(response[2], "session.json")
    require(session["accountId"] == grant["accountId"] and session["sessionId"] == payload["sessionId"],
            "session identity")
    require(session["text"].encode("utf-8") == payload["text"].encode("utf-8"), "original bytes changed")
    require(session["textSha256"] == expected_receipt["textSha256"] and
            session["completedAt"] == payload["completedAt"] and
            session["startedAt"] == payload["startedAt"] and
            session["schemaVersion"] == payload["schemaVersion"], "original immutable fields")
    return session


def count_originals(account, session_id):
    account, session_id = str(uuid.UUID(account)), str(uuid.UUID(session_id))
    return db_query("SELECT count(*) FROM genesis.originals WHERE owner_id='" + account +
                    "' AND session_id='" + session_id + "'")


def start_partial_archive(client, grant, payload):
    body = encode(payload)
    client.putrequest("POST", "/api/v1/sessions", skip_host=True)
    client.putheader("Host", "minimaltype-backend.invalid")
    client.putheader("Authorization", "Bearer " + grant["accessToken"])
    client.putheader("Content-Type", "application/json")
    client.putheader("X-Expected-Account", grant["accountId"])
    client.putheader("Idempotency-Key", payload["operationId"])
    client.putheader("Content-Length", str(len(body)))
    client.endheaders()
    client.send(body[:16])
    return body[16:]


def wait_until_archive_busy(port, grant):
    # The slot is acquired before body reading, so the partially uploaded
    # request can be synchronized against a second actual HTTP request.
    busy = 0
    for _ in range(30):
        response = wire("GET", port, "account", grant)
        if response[0] == 503:
            busy += 1
            if busy == 2:
                return True
        else:
            busy = 0
        time.sleep(0.03)
    return False


@contextlib.contextmanager
def held_archive(port, uploader, payload, probe_grant):
    # First establish a free slot. Probe requests share the narrow auth slot,
    # so a simultaneous probe may legitimately reject the initial request
    # before it starts reading the body. Retry ONLY an observed early 503.
    for _ in range(3):
        for _ in range(40):
            if wire("GET", port, "account", probe_grant)[0] == 200:
                break
            time.sleep(0.025)
        else:
            raise AssertionError("archive slot did not become available")
        with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=7)) as client:
            remainder = start_partial_archive(client, uploader, payload)
            if not select.select([client.sock], [], [], 0.06)[0]:
                if wait_until_archive_busy(port, probe_grant):
                    yield client, remainder
                    return
            if select.select([client.sock], [], [], 0)[0]:
                response = client.getresponse()
                require(response.status == 503, "unexpected early response to partial upload")
                response.read()
                continue
            raise AssertionError("slow upload did not reserve the archive slot")
    raise AssertionError("all partial upload attempts rejected before admission")


def run_archive(port, grant, other):
    require(db_query("SELECT marker FROM public.lab_marker") == "GENESIS_SYNTHETIC_LAB_ONLY", "not lab DB")
    owner, foreign = grant["accountId"], other["accountId"]

    # Real verified accounts have no implicit paid entitlement.
    error(wire("GET", port, "account"), 401, "unauthenticated")
    require(account_summary(port, grant)["entitlements"] == [], "new account implicit entitlement")
    require(account_summary(port, other)["entitlements"] == [], "second account implicit entitlement")
    payload = archive_payload()
    error(archive(port, grant, payload), 403, "cloud_not_entitled")
    require(count_originals(owner, payload["sessionId"]) == "0", "unentitled write persisted")
    explicit_entitlement(owner)
    require(account_summary(port, grant)["entitlements"] == ["cloud_sync"], "explicit entitlement not reflected")
    error(wire("POST", port, "sessions", body=encode(payload), expected=owner,
               operation=payload["operationId"]), 401, "unauthenticated")
    error(archive(port, grant, payload, expected=foreign), 403, "forbidden")
    error(wire("POST", port, "sessions", grant, encode(payload), operation=payload["operationId"]),
          400, "validation_error")
    error(wire("POST", port, "sessions", grant, b'{"x":1,"x":2}', owner, payload["operationId"]),
          400, "validation_error")
    error(archive(port, grant, payload, operation=str(uuid.uuid4())), 400, "validation_error")
    print("PASS archive authentication/expected-account binding and explicit cloud entitlement")

    response = archive(port, grant, payload)
    require(response[0] == 201 and response[1].get("Cache-Control") == "no-store", "new archive")
    receipt = validate_schema(response[2], "archive-receipt.json")
    require(receipt["accountId"] == owner and receipt["sessionId"] == payload["sessionId"] and
            receipt["operationId"] == payload["operationId"] and
            receipt["textSha256"] == hashlib.sha256(payload["text"].encode("utf-8")).hexdigest(),
            "receipt identity/digest")
    session = verify_original(port, grant, payload, receipt)
    require(session["metadata"] == {"title": None, "tags": [], "status": "draft"} and
            session["lifecycleRevision"] == "1" and session["trashedAt"] is None, "initial metadata")
    replay = archive(port, grant, payload)
    require(replay[0] == 200 and validate_schema(replay[2], "archive-receipt.json") == receipt, "idempotent receipt")
    altered = dict(payload, text=payload["text"] + " changed")
    error(archive(port, grant, altered), 409, "operation_conflict")
    error(load(port, other, payload["sessionId"]), 404, "not_found")
    error(load(port, grant, payload["sessionId"], foreign), 403, "forbidden")
    purged_id = str(uuid.uuid4())
    db_query("INSERT INTO genesis.purged_sessions(owner_id,session_id) VALUES ('" +
             str(uuid.UUID(owner)) + "','" + purged_id + "')")
    error(load(port, grant, purged_id), 410, "session_purged")
    error(load(port, other, purged_id), 404, "not_found")
    print("PASS real 201/200 stable receipt and independent complete original, owner-scoped 404/403")

    # Read mutable metadata without altering the immutable original. Invalid
    # persisted metadata fails closed rather than emitting an invalid DTO.
    identifier = str(uuid.UUID(payload["sessionId"]))
    owner_literal = str(uuid.UUID(owner))
    where = " WHERE owner_id='" + owner_literal + "' AND session_id='" + identifier + "'"
    db_query("UPDATE genesis.session_state SET title='Synthetic title', tags=ARRAY['one','two'], "
             "status='revised', revision=2, trashed_at='2026-12-29T19:00:00Z'" + where)
    session = verify_original(port, grant, payload, receipt)
    require(session["metadata"] == {"title": "Synthetic title", "tags": ["one", "two"], "status": "revised"}
            and session["lifecycleRevision"] == "2" and session["trashedAt"] == "2026-12-29T19:00:00.000Z",
            "complete read model")
    error(archive(port, grant, payload), 409, "session_trashed")
    db_query("UPDATE genesis.session_state SET tags=ARRAY[repeat('x',257)]" + where)
    error(load(port, grant, identifier), 503, "temporarily_unavailable")
    db_query("UPDATE genesis.session_state SET tags=ARRAY['one','two'], metadata_version=2" + where)
    error(load(port, grant, identifier), 503, "temporarily_unavailable")
    db_query("UPDATE genesis.session_state SET metadata_version=1, trashed_at=NULL, revision=3" + where)
    verify_original(port, grant, payload, receipt)
    print("PASS typed metadata and lifecycle read; invalid stored metadata fails closed")

    # Simulate lost response after commit: observe that the server emitted the
    # 201 header only after commit, then close without reading receipt bytes.
    lost = archive_payload()
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=5)) as client:
        client.request("POST", "/api/v1/sessions", encode(lost),
                       {"Host": "minimaltype-backend.invalid", "Content-Type": "application/json",
                        "Authorization": "Bearer " + grant["accessToken"],
                        "X-Expected-Account": owner, "Idempotency-Key": lost["operationId"]})
        require(client.getresponse().status == 201, "response-lost first commit")
    replay_lost = archive(port, grant, lost)
    require(replay_lost[0] == 200 and count_originals(owner, lost["sessionId"]) == "1", "lost receipt replay")
    verify_original(port, grant, lost, validate_schema(replay_lost[2], "archive-receipt.json"))
    failing = archive_payload("11111111-1111-4111-8111-000000000999")
    error(archive(port, grant, failing), 503, "temporarily_unavailable")
    error(load(port, grant, failing["sessionId"]), 404, "not_found")
    require(count_originals(owner, failing["sessionId"]) == "0", "failed receipt left original")
    print("PASS abandoned response after commit retries safely; injected SQL failure rolls back")

    maximum = 13 * 1024 * 1024
    invalid_operation = str(uuid.uuid4())
    unauthorized_large = wire("POST", port, "sessions", body=b"x", expected=owner,
                              operation=invalid_operation, extra={"Content-Length": str(maximum+1)})
    error(unauthorized_large, 401, "unauthenticated")
    require(unauthorized_large[1].get("Connection") == "close", "rejected oversized upload not closed")
    wrong_owner_large = wire("POST", port, "sessions", grant, b"x", foreign, invalid_operation,
                             {"Content-Length": str(maximum+1)})
    error(wrong_owner_large, 403, "forbidden")
    error(wire("POST", port, "sessions", grant, b"x", owner, invalid_operation,
               {"Content-Length": str(maximum + 1)}), 413, "text_too_large")
    chunks = (b"x" * 1024 * 1024 for _ in range(13))
    def oversized():
        yield from chunks
        yield b"x"
    error(wire("POST", port, "sessions", grant, oversized(), owner, invalid_operation, chunked=True),
          413, "text_too_large")

    # Body-timeout and concurrent admission checks use an actual slow socket.
    slow = archive_payload()
    with held_archive(port, grant, slow, grant) as (client, _):
        parallel = archive_payload()
        error(archive(port, grant, parallel), 503, "temporarily_unavailable")
        result = client.getresponse()
        error((result.status, dict(result.getheaders()), result.read()), 503, "temporarily_unavailable")
    require(count_originals(owner, slow["sessionId"]) == "0" and
            count_originals(owner, parallel["sessionId"]) == "0", "slow or busy write persisted")
    # Abort and verify release.
    aborted = archive_payload()
    with held_archive(port, grant, aborted, grant):
        pass
    for _ in range(50):
        if wire("GET", port, "account", grant)[0] == 200:
            break
        time.sleep(0.03)
    else:
        raise AssertionError("aborted transport did not release slot")
    print("PASS declared/chunked oversized body, slow timeout, parallel admission and abort release")

    # Logout may run on its separate auth slot while archive waits for body.
    # After the explicit revocation commits, the stale verified context is
    # rejected by the writing transaction, not merely by the HTTP precheck.
    explicit_entitlement(foreign)
    pending = archive_payload()
    with held_archive(port, other, pending, grant) as (client, remainder):
        require(wire("POST", port, "auth/logout", other, b"", expected=other["accountId"])[0] == 204, "concurrent logout")
        client.send(remainder)
        result = client.getresponse()
        error((result.status, dict(result.getheaders()), result.read()), 401, "unauthenticated")
    require(count_originals(foreign, pending["sessionId"]) == "0", "revoked pending archive persisted")
    error(wire("GET", port, "account", other), 401, "unauthenticated")
    print("PASS actual logout during pending HTTP body, transaction revalidation rejects revoked credential")

    # A full-size response stays admitted until its actual transmission,
    # even after the DB connection is returned. A second large read must not
    # generate another large response while the first receiver is stalled.
    large = archive_payload()
    large["text"] = "\x00" * 2_000_000
    large_result = archive(port, grant, large)
    require(large_result[0] == 201, "large synthetic archive")
    headers = {"Host": "minimaltype-backend.invalid", "Authorization": "Bearer " + grant["accessToken"],
               "X-Expected-Account": owner}
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=5)) as stalled:
        stalled.connect()
        stalled.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
        stalled.request("GET", "/api/v1/sessions/" + large["sessionId"], headers=headers)
        first = stalled.getresponse()
        require(first.status == 200, "large response did not start")
        error(load(port, grant, large["sessionId"]), 503, "temporarily_unavailable")
        first.close()
    for _ in range(100):
        if wire("GET", port, "account", grant)[0] == 200:
            break
        time.sleep(0.03)
    else:
        raise AssertionError("response abort did not release admission")
    print("PASS large slow response holds lane through send, second refused, abort releases")

    # Losing a paid entitlement must not hide an owned archived original.
    db_query("UPDATE genesis.entitlements SET valid_until=clock_timestamp()-interval '1 second' "
             "WHERE owner_id='" + owner_literal + "'")
    require(account_summary(port, grant)["entitlements"] == [], "expired entitlement still active")
    verify_original(port, grant, payload, receipt)
    error(archive(port, grant, archive_payload()), 403, "cloud_not_entitled")
    print("PASS retained original remains readable after entitlement expiry; writes denied")
