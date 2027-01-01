"""Actual disabled production archive loopback acceptance; synthetic fixtures only."""
import contextlib
import hashlib
import http.client
import json
from pathlib import Path
import socket
import sys
import time
from urllib.parse import urlencode

from http_support import error, require
from wire_contract import audit_exchange

PORT = int(sys.argv[1])
MARKER = Path(sys.argv[2])
HOST = "minimaltype-prod-archive.invalid"
KEY_ID = "X-MinimalType-Production-Archive-Key-Id"
KEY = "X-MinimalType-Production-Archive-Key"
READY = "/internal/v1/prod-archive/ready"
BASE = "/api/v1"
BODY_LIMIT = 3700000


def owner(n):
    return f"00000000-0000-4000-8000-{200000+n:012d}"


def token(n, lane="initial"):
    # Fixed synthetic 020 fixture only, not a random production bearer.
    return hashlib.sha256(f"typed-tenant-020-{lane}-{n}".encode()).hexdigest()


def headers(n=None, lane="initial", expected=None, extra=None, bearer=None):
    result = {"Host": HOST, KEY_ID: "archive-lab", KEY: "c" * 64}
    if n is not None:
        result["Authorization"] = "Bearer " + token(n, lane)
    if bearer is not None:
        result["Authorization"] = "Bearer " + bearer
    if expected is not None:
        result["X-Expected-Account"] = owner(expected) if isinstance(expected, int) else expected
    for k, v in (extra or {}).items():
        if v is None:
            result.pop(k, None)
        else:
            result[k] = v
    return result


def secured(response):
    status, hdr, _ = response
    require(hdr.get("Cache-Control") == "no-store" and hdr.get("X-Content-Type-Options") == "nosniff" and
            hdr.get("Referrer-Policy") == "no-referrer", "archive private response headers")
    require("Access-Control-Allow-Origin" not in hdr and "Set-Cookie" not in hdr, "unexpected browser authority")
    return status


def read_response(peer):
    response = http.client.HTTPResponse(peer)
    response.begin()
    return response.status, dict(response.getheaders()), response.read()


def wire(method, path, n=None, lane="initial", expected=None, payload=None, extra=None, bearer=None):
    hdr = headers(n, lane, expected, extra, bearer)
    body = None
    if payload is not None:
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        hdr.setdefault("Content-Type", "application/json")
        hdr.setdefault("Idempotency-Key", payload["operationId"])
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", PORT, timeout=8)) as client:
        client.request(method, path, body, hdr)
        response = client.getresponse()
        result = response.status, dict(response.getheaders()), response.read()
    secured(result)
    audit_exchange(method, path, body, hdr, result)
    return result


def ok(response, expected=200):
    require(secured(response) == expected, "unexpected successful archive status")
    return json.loads(response[2])


def ready(expect=200, repeat=1):
    for _ in range(repeat):
        result = wire("GET", READY)
        if expect == 200:
            require(ok(result) == {"status": "ok"}, "ready snapshot shape")
        else:
            error(result, 503, "temporarily_unavailable")


def payload(n, kind, number):
    original = f"Synthetic HTTP owner {n} — {kind}\r\n文字 e\u0301 😀\x00" + "z" * 4300
    return {"sessionId": f"00000000-0000-4000-8000-{number:012d}",
            "operationId": f"11111111-1111-4111-8111-{number:012d}", "schemaVersion": 1,
            "text": original, "startedAt": None, "completedAt": "2026-12-29T13:24:00.000Z"}


def archive(n, value, lane="initial", expected=None, extra=None):
    return wire("POST", BASE+"/sessions", n, lane, n if expected is None else expected, value, extra)


def receipt(n, value, response, status=201):
    actual = ok(response, status)
    digest = hashlib.sha256(value["text"].encode()).hexdigest()
    expected = {"accountId": owner(n), "sessionId": value["sessionId"], "operationId": value["operationId"],
                "schemaVersion": 1, "textSha256": digest, "completedAt": value["completedAt"],
                "originalRevision": "1", "changeSequence": actual["changeSequence"], "result": "archived"}
    require(actual == expected, "archive receipt exact identity/integrity fields")
    return actual


def load(n, value, lane="discoverable", expected=None):
    return wire("GET", BASE+"/sessions/"+value["sessionId"], n, lane, n if expected is None else expected)


def verify_original(n, value, committed, lane="discoverable"):
    actual = ok(load(n, value, lane))
    require(actual["accountId"] == owner(n) and actual["sessionId"] == value["sessionId"] and
            actual["text"].encode() == value["text"].encode() and actual["textSha256"] == committed["textSha256"] and
            actual["schemaVersion"] == 1 and actual["startedAt"] is None and
            actual["completedAt"] == value["completedAt"], "independent exact original bytes and metadata")


def raw_headers(method, path, hdr):
    return (method + " " + path + " HTTP/1.1\r\n" + "".join(k+": "+v+"\r\n" for k, v in hdr) + "\r\n").encode("ascii")


def raw_denial(method, path, hdr, body=b""):
    # Some conflicting wire headers are refused by Warp before WAI. Require
    # actual refusal; no claim that a pre-handler parser response is JSON.
    with contextlib.closing(socket.create_connection(("127.0.0.1", PORT), timeout=7)) as peer:
        peer.settimeout(8)
        try:
            peer.sendall(raw_headers(method, path, hdr) + body)
            result = read_response(peer)
        except (ConnectionResetError, BrokenPipeError, http.client.RemoteDisconnected):
            return
        require(result[0] in (400, 401, 403, 404, 413), "ambiguous wire request was not refused")


def boundary():
    ready()
    for extra in ({KEY: None}, {KEY: "a"*64}, {KEY_ID: "entry-active"}, {"Host": HOST+":80"},
                  {"X-MinimalType-Production-Entry-Key": "a"*64}, {"X-MinimalType-Alpha-Key": "c"*64},
                  {"X-MinimalType-Unknown": "anything"}, {"Origin": "https://example.invalid"},
                  {"Cookie": "irrelevant=1"}, {"Referer": "https://example.invalid/"},
                  {"Sec-Fetch-User": "?1"}, {"Forwarded": "host=example.invalid"},
                  {"X-Forwarded-Path": "/foo"}, {"X-Rewrite-Url": "/api/v1/account"}):
        error(wire("GET", BASE+"/account", 1, extra=extra), 403, "forbidden")
    for bearer in ("O"*64, "K"*64, "X"*64, "bad", "U"*64):
        error(wire("GET", BASE+"/account", bearer=bearer), 401, "unauthenticated")
    error(wire("GET", BASE+"/account"), 401, "unauthenticated")
    error(wire("GET", BASE+"/account", 1, expected=2), 400, "validation_error")
    error(wire("GET", READY, 1), 400, "validation_error")
    error(wire("GET", READY, expected=1), 400, "validation_error")
    error(wire("GET", READY+"?probe=1"), 400, "validation_error")
    error(wire("POST", READY), 405, "validation_error")
    error(wire("GET", READY, extra={KEY: None}), 403, "forbidden")
    for path in ("/internal/v1/prod-entry/auth/challenge", BASE+"/auth/logout", BASE+"/sessions/../account", READY+"/"):
        # No logout/entry/lifecycle route belongs to this isolated composition.
        result = wire("POST" if "challenge" in path or "logout" in path else "GET", path, 1)
        require(result[0] in (400, 404), "unexpected route activation")
    base = list(headers(1).items())
    for duplicate in (("Host", HOST), (KEY, "c"*64), (KEY_ID, "archive-lab"),
                      ("Authorization", "Bearer "+token(2)), ("X-Expected-Account", owner(2))):
        hdr = base + [("X-Expected-Account", owner(1))] if duplicate[0] == "X-Expected-Account" else base
        path = BASE+"/sync/pull?limit=1" if duplicate[0] == "X-Expected-Account" else BASE+"/account"
        raw_denial("GET", path, hdr+[duplicate])
    invalid = payload(1, "never", 230097)
    body = json.dumps(invalid, ensure_ascii=False).encode()
    data_headers = list(headers(1, expected=1).items()) + [("Content-Type", "application/json"), ("Idempotency-Key", invalid["operationId"])]
    raw_denial("POST", BASE+"/sessions", data_headers+[("Content-Length", str(len(body))), ("Content-Length", str(len(body)))], body)
    raw_denial("POST", BASE+"/sessions", data_headers+[("Content-Length", str(len(body))), ("Transfer-Encoding", "chunked")], body)
    print("PASS distinct archive authority, no entry/lifecycle routes, genuine legacy/Alpha/dual namespace denials and raw header/framing negatives")


def new_archive_examples():
    created = {}
    for n in (1, 2):
        account = ok(wire("GET", BASE+"/account", n))
        require(account["accountId"] == owner(n) and "cloud_sync" in account["entitlements"], "typed owner account summary")
        value = payload(n, "shared", 230001)
        unique = payload(n, "unique", 230010+n)
        for p in (value, unique):
            committed = receipt(n, p, archive(n, p))
            repeated = receipt(n, p, archive(n, p, "discoverable"), 200)
            require(repeated == committed, "idempotent HTTP receipt changed")
            verify_original(n, p, committed)
            created[(n, p["sessionId"])] = (p, committed)
        changed = dict(value, text=value["text"]+" changed")
        error(archive(n, changed), 409, "operation_conflict")
        verify_original(n, value, created[(n, value["sessionId"])][1])
        error(archive(n, unique, extra={"Idempotency-Key": value["operationId"]}), 400, "validation_error")
        error(archive(n, unique, expected=3-n), 403, "forbidden")
        error(load(n, unique, expected=3-n), 403, "forbidden")
    for n in (1, 2):
        donor, donor_receipt = created[(n, payload(n, "unique", 230010+n)["sessionId"])]
        verify_original(n, donor, donor_receipt)
        error(load(3-n, donor), 404, "not_found")
        verify_original(n, donor, donor_receipt)
        shared, shared_receipt = created[(n, payload(n, "shared", 230001)["sessionId"])]
        verify_original(n, shared, shared_receipt)
    print("PASS two production owners with colliding valid scoped IDs, exact independent originals, 201/200 idempotent receipts and foreign denial")
    return created


def delta(n, cursor=None):
    query = {"limit": "1"}
    if cursor is not None:
        query["cursor"] = cursor
    return wire("GET", BASE+"/sync/pull?"+urlencode(query), n, expected=n)


def snapshot(n, cursor=None, export=False):
    path = BASE+("/export/snapshot" if export else "/sync/snapshot")
    if cursor is not None:
        path += "?"+urlencode({"page": cursor})
    return wire("GET", path, n, expected=n)


def frozen_windows():
    frozen = {}
    for n in (1, 2):
        first = ok(delta(n))
        require(first["accountId"] == owner(n) and first["hasMore"], "actual frozen delta continuation required")
        token_delta = first["nextCursor"]
        donor = ok(delta(n, token_delta))
        error(delta(3-n, token_delta), 410, "cursor_expired")
        require(ok(delta(n, token_delta)) == donor, "live donor delta changed after foreign refusal")
        start = ok(snapshot(n))
        require(start["accountId"] == owner(n) and start["nextPage"] is not None, "actual bounded snapshot continuation required")
        page_token = start["nextPage"]
        page_donor = ok(snapshot(n, page_token))
        error(snapshot(3-n, page_token), 410, "cursor_expired")
        require(ok(snapshot(n, page_token)) == page_donor, "live donor snapshot changed after foreign refusal")
        # Reviewed snapshot contract intentionally shares an owner/epoch/high-water
        # immutable manifest between recovery and export. The endpoint still
        # revalidates its own capability, independently of the token.
        require(ok(snapshot(n, page_token, export=True)) == page_donor, "same-owner retained export continuation changed shared manifest")
        export = ok(snapshot(n, export=True))
        require(export["accountId"] == owner(n) and export["nextPage"] is not None, "actual export continuation required")
        export_token = export["nextPage"]
        export_donor = ok(snapshot(n, export_token, export=True))
        error(snapshot(3-n, export_token, export=True), 410, "cursor_expired")
        require(ok(snapshot(n, export_token, export=True)) == export_donor, "live export donor changed after foreign denial")
        require(ok(snapshot(n, export_token)) == export_donor, "entitled recovery changed shared manifest")
        error(delta(n, page_token), 410, "cursor_expired")
        error(snapshot(n, token_delta), 410, "cursor_expired")
        frozen[n] = first, start
    print("PASS actual live owner-bound delta, recovery and export snapshot continuations before/after foreign refusal and purpose substitution")
    return frozen


def wait_label(label, seconds=2.5):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if label in MARKER.read_text().splitlines():
            return
        time.sleep(0.01)
    raise AssertionError("actual archive body-read witness not observed: "+label)


def partial(peer, n, p, label, lane="initial"):
    encoded = json.dumps(p, ensure_ascii=False, separators=(",", ":")).encode()
    hdr = list(headers(n, lane, n).items()) + [("Content-Type", "application/json"),
            ("Idempotency-Key", p["operationId"]), ("Content-Length", str(len(encoded))), ("X-Archive-Lab-Observe", label)]
    peer.sendall(raw_headers("POST", BASE+"/sessions", hdr)+encoded[:1])
    return encoded[1:]


def raw_oversize():
    p = payload(1, "oversize", 230096)
    base = list(headers(1, expected=1).items()) + [("Content-Type", "application/json"), ("Idempotency-Key", p["operationId"])]
    with contextlib.closing(socket.create_connection(("127.0.0.1", PORT), timeout=7)) as peer:
        peer.settimeout(8)
        peer.sendall(raw_headers("POST", BASE+"/sessions", base+[("Content-Length", str(BODY_LIMIT+1))]))
        result = read_response(peer)
        secured(result)
        error(result, 413, "text_too_large")
    chunk = b"x" * (BODY_LIMIT+1)
    with contextlib.closing(socket.create_connection(("127.0.0.1", PORT), timeout=7)) as peer:
        peer.settimeout(8)
        peer.sendall(raw_headers("POST", BASE+"/sessions", base+[("Transfer-Encoding", "chunked")]) +
                     hex(len(chunk))[2:].encode()+b"\r\n"+chunk+b"\r\n0\r\n\r\n")
        result = read_response(peer)
        secured(result)
        error(result, 413, "text_too_large")
    error(load(1, p), 404, "not_found")


def resource_and_revoke():
    raw_oversize()
    a, b = payload(1, "slow", 230021), payload(2, "slow", 230022)
    refused = payload(1, "overload", 230099)
    with contextlib.ExitStack() as stack:
        one = stack.enter_context(socket.create_connection(("127.0.0.1", PORT), timeout=7))
        two = stack.enter_context(socket.create_connection(("127.0.0.1", PORT), timeout=7))
        one.settimeout(8)
        two.settimeout(8)
        remainder_a = partial(one, 1, a, "hold-one")
        wait_label("hold-one")
        partial(two, 2, b, "hold-two")
        wait_label("hold-two")
        wait_label("leases-observed")
        error(archive(1, refused), 503, "temporarily_unavailable")
        ready()  # actual readiness independent of both held work leases.
        one.sendall(remainder_a)
        commit_a = receipt(1, a, read_response(one))
        error(read_response(two), 503, "temporarily_unavailable")  # actual 4s incomplete body deadline.
    error(load(2, b), 404, "not_found")
    error(load(1, refused), 404, "not_found")
    commit_b = receipt(2, b, archive(2, b))
    require(receipt(2, b, archive(2, b), 200) == commit_b, "explicit timeout retry duplicated archive")
    verify_original(1, a, commit_a)
    verify_original(2, b, commit_b)
    abandoned = payload(2, "aborted", 230095)
    with contextlib.closing(socket.create_connection(("127.0.0.1", PORT), timeout=7)) as peer:
        partial(peer, 2, abandoned, "abort")
        wait_label("abort")
    # Actual typed revocation by the independent restricted Haskell bearer
    # connection occurs after admission/lookup/body witness, before commit.
    revoked = payload(1, "revoked", 230098)
    with contextlib.closing(socket.create_connection(("127.0.0.1", PORT), timeout=7)) as peer:
        peer.settimeout(8)
        rest = partial(peer, 1, revoked, "revoke", "discoverable")
        wait_label("revoke")
        wait_label("revoked")
        peer.sendall(rest)
        error(read_response(peer), 401, "unauthenticated")
    error(load(1, revoked, "initial"), 404, "not_found")
    error(load(2, abandoned), 404, "not_found")
    error(wire("GET", BASE+"/account", 1, "discoverable"), 401, "unauthenticated")
    require(ok(wire("GET", BASE+"/account", 1))["accountId"] == owner(1), "independent surviving production bearer")
    ready()
    print("PASS actual known/chunked body cap, both leases observed, overload/ready, deadline, explicit retry, abort and typed revoke-during-body revalidation")
    return {1: (a, commit_a), 2: (b, commit_b)}


def verify_frozen_after_append(frozen, added):
    for n in (1, 2):
        first, start = frozen[n]
        added_payload, committed = added[n]
        # Complete original frozen delta window after a new archival write.
        page = first
        changes = list(page["changes"])
        for _ in range(20):
            if not page["hasMore"]:
                break
            page = ok(delta(n, page["nextCursor"]))
            require(page["accountId"] == owner(n) and page["highWater"] == first["highWater"], "frozen delta moved")
            changes += page["changes"]
        require(not page["hasMore"] and len(changes) == int(first["highWater"]) and
                all(c["sessionId"] != added_payload["sessionId"] for c in changes), "old delta lost or included later write")
        resumed = ok(delta(n, page["nextCursor"]))
        require(len(resumed["changes"]) == 1 and resumed["changes"][0]["sessionId"] == added_payload["sessionId"] and
                resumed["changes"][0]["sequence"] == committed["changeSequence"], "delta resume missing exact later original")
        page = start
        sessions = list(page["sessions"])
        for _ in range(20):
            if page["nextPage"] is None:
                break
            page = ok(snapshot(n, page["nextPage"]))
            require(page["accountId"] == owner(n) and page["snapshotId"] == start["snapshotId"] and
                    page["highWater"] == start["highWater"], "frozen snapshot moved")
            sessions += page["sessions"]
        require(page["nextPage"] is None and len(sessions) == int(start["highWater"]) and
                all(s["accountId"] == owner(n) and s["sessionId"] != added_payload["sessionId"] for s in sessions) and
                len({s["sessionId"] for s in sessions}) == len(sessions), "old snapshot lost/included later write/duplicates")
        by_id = {s["sessionId"]: s for s in sessions}
        for original in (payload(n, "shared", 230001), payload(n, "unique", 230010+n)):
            require(by_id[original["sessionId"]]["text"].encode() == original["text"].encode(), "old snapshot changed original bytes")
        from_snapshot = ok(delta(n, page["resumeCursor"]))
        require(len(from_snapshot["changes"]) == 1 and from_snapshot["changes"][0]["sessionId"] == added_payload["sessionId"] and
                from_snapshot["changes"][0]["sequence"] == committed["changeSequence"], "snapshot resume missing later original")
    print("PASS HTTP frozen delta/snapshot after intervening writes and exact resumed change")


def expired_entitlement():
    # The guarded Haskell synthetic fixture expires exactly owner 2's cloud
    # entitlement and restores it afterwards. A live export page token does
    # not confer upload/synchronization rights even to its own owner.
    error(delta(2), 403, "cloud_not_entitled")
    error(snapshot(2), 403, "cloud_not_entitled")
    error(archive(2, payload(2, "expired-entitlement", 230094)), 403, "cloud_not_entitled")
    exported = ok(snapshot(2, export=True))
    next_page = exported["nextPage"]
    require(next_page is not None, "actual retained export continuation under expired cloud entitlement")
    donor = ok(snapshot(2, next_page, export=True))
    error(snapshot(2, next_page), 403, "cloud_not_entitled")
    error(snapshot(1, next_page, export=True), 410, "cursor_expired")
    require(ok(snapshot(2, next_page, export=True)) == donor, "live retained export donor changed after capability/foreign refusals")
    p = payload(2, "unique", 230012)
    original = ok(load(2, p))
    require(original["text"].encode() == p["text"].encode(), "retained original unavailable after entitlement expiry")
    print("PASS actual expired cloud entitlement denies sync/upload/shared export-token elevation, preserves independent retained export/original")


if __name__ == "__main__":
    if len(sys.argv) > 3:
        if sys.argv[3] == "entitlement":
            expired_entitlement()
        elif sys.argv[3] == "wrong-role":
            ready(503)
            error(wire("GET", BASE+"/account", 1), 503, "temporarily_unavailable")
            error(archive(1, payload(1, "wrong-role", 230093)), 503, "temporarily_unavailable")
            print("PASS actual wrong archive connector denied with sanitized 503, no fallback")
        else:
            require(sys.argv[3] == "ready", "unexpected synthetic mode")
            ready(int(sys.argv[4]), int(sys.argv[5]) if len(sys.argv) > 5 else 1)
            print("PASS actual archive key-only readiness observation (no role details)")
    else:
        boundary()
        new_archive_examples()
        frozen = frozen_windows()
        added = resource_and_revoke()
        verify_frozen_after_append(frozen, added)
