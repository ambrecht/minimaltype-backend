"""A real authenticated delta window over disposable PostgreSQL; no private data."""
import base64
import hashlib
import hmac
import json
from urllib.parse import urlencode

from archive_http import archive, archive_payload, explicit_entitlement, verify_original, wire
from http_support import db_query, error, require, validate_schema


def pull(port, grant, cursor=None, limit=None):
    query = {}
    if cursor is not None:
        query["cursor"] = cursor
    if limit is not None:
        query["limit"] = limit
    path = "sync/pull" + ("?" + urlencode(query) if query else "")
    return wire("GET", port, path, grant, expected=grant["accountId"])


def page(response, grant, after, high_water, expected_payloads, more):
    require(response[0] == 200, "delta request")
    # Actual response schema including refs is validated by wire_contract.
    result = json.loads(response[2])
    require(result["accountId"] == grant["accountId"] and
            result["afterSequence"] == str(after) and
            result["highWater"] == str(high_water) and result["hasMore"] == more,
            "delta boundary")
    require(result["changes"] == [
        {"sequence": str(after + i + 1), "sessionId": payload["sessionId"],
         "kind": "archived", "revisionId": None, "resourceRevision": "1"}
        for i, payload in enumerate(expected_payloads)], "typed contiguous changes")
    return result


def synthetic_cursor(account, epoch, position, frozen, expires):
    # The lab-only injected key, never used by a deployable service.
    payload = f"{account}|{epoch}|{position}|{frozen}|{expires}".encode()
    mac = hmac.new(bytes([29]) * 32, b"minimaltype.sync.cursor.v1\x00" + payload, hashlib.sha256).digest()
    encode = lambda value: base64.urlsafe_b64encode(value).rstrip(b"=").decode()
    return "v1." + encode(payload) + "." + encode(mac)


def run_sync(port, grant, other, reauthenticate):
    error(pull(port, grant), 403, "cloud_not_entitled")
    explicit_entitlement(grant["accountId"])
    empty = page(pull(port, grant), grant, 0, 0, [], False)
    payloads, receipts = [], []

    def append_original():
        payload = archive_payload()
        response = archive(port, grant, payload)
        require(response[0] == 201, "sync original archive")
        payloads.append(payload)
        receipts.append(validate_schema(response[2], "archive-receipt.json"))

    for _ in range(5):
        append_original()
    first = page(pull(port, grant, empty["nextCursor"], 2), grant, 0, 5, payloads[:2], True)
    cursor = first["nextCursor"]
    for _ in range(2):
        append_original()
    second = page(pull(port, grant, cursor, 2), grant, 2, 5, payloads[2:4], True)
    require(page(pull(port, grant, cursor, 2), grant, 2, 5, payloads[2:4], True) == second,
            "retry within frozen window changed page")
    fresh = reauthenticate()
    require(fresh["accountId"] == grant["accountId"] and fresh["accessToken"] != grant["accessToken"],
            "fresh account-scoped credential")
    final = page(pull(port, fresh, second["nextCursor"], 2), grant, 4, 5, payloads[4:5], False)
    page(pull(port, fresh, final["nextCursor"], 2), grant, 5, 7, payloads[5:], False)
    for payload, receipt in zip(payloads, receipts):
        verify_original(port, fresh, payload, receipt)
    print("PASS typed delta, frozen high-water, stable page retry, reauthentication and all seven originals")

    error(wire("GET", port, "sync/pull"), 401, "unauthenticated")
    error(wire("GET", port, "sync/pull", grant), 400, "validation_error")
    error(wire("GET", port, "sync/pull", grant, expected=other["accountId"]), 403, "forbidden")
    error(pull(port, other, cursor), 410, "cursor_expired")
    changed = cursor[:-1] + ("B" if cursor[-1] == "A" else "A")
    error(pull(port, grant, changed), 410, "cursor_expired")
    for query in ("limit=0", "limit=501", "limit=99999999999999999999", "limit=1&limit=2",
                  "cursor=", "cursor", "unknown=1", "cursor=x&cursor=y"):
        error(wire("GET", port, "sync/pull?" + query, grant, expected=grant["accountId"]),
              400, "validation_error")
    account, epoch = grant["accountId"], first["epoch"]
    now = int(db_query("SELECT floor(extract(epoch FROM clock_timestamp()))::bigint"))
    for position, frozen, expires in [(2, 5, now - 1), (8, "-", now + 60),
                                      (2, 9, now + 60), (9223372036854775808, "-", now + 60)]:
        error(pull(port, grant, synthetic_cursor(account, epoch, position, frozen, expires)),
              410, "cursor_expired")
    db_query("UPDATE genesis.accounts SET sync_epoch=gen_random_uuid() WHERE owner_id='" + account + "'")
    error(pull(port, grant, cursor), 410, "cursor_expired")
    reset = page(pull(port, grant, limit=500), grant, 0, 7, payloads, False)
    require(reset["epoch"] != epoch, "new epoch was not reflected")
    db_query("DELETE FROM genesis.changes WHERE owner_id='" + account + "' AND seq=3")
    error(pull(port, grant, limit=500), 503, "temporarily_unavailable")
    db_query("UPDATE genesis.entitlements SET valid_until=clock_timestamp()-interval '1 second' WHERE owner_id='" + account + "'")
    error(pull(port, grant, reset["nextCursor"]), 403, "cloud_not_entitled")
    print("PASS synthetic missing change fails closed; cursor conveys no entitlement")
    print("PASS cursor tampering, foreign account, expiry, overflow, future window, stale epoch and malformed query")
