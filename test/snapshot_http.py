"""A new device restores a frozen archive via actual HTTP, including a new server process."""
import contextlib
import hashlib
import socket
import time
import json
import select
import subprocess
from urllib.parse import urlencode

from archive_http import archive, archive_payload, explicit_entitlement, wire
from http_support import db_query, error, require, validate_schema
from sync_http import pull


def snapshot(port, grant, page_token=None):
    query = "?" + urlencode({"page": page_token}) if page_token is not None else ""
    return wire("GET", port, "sync/snapshot" + query, grant, expected=grant["accountId"])


def export_snapshot(port, grant, page_token=None):
    query = "?" + urlencode({"page": page_token}) if page_token is not None else ""
    return wire("GET", port, "export/snapshot" + query, grant, expected=grant["accountId"])


def verified_page(response, grant, high_water):
    require(response[0] == 200 and len(response[2]) <= 16 * 1024 * 1024, "bounded snapshot response")
    page = json.loads(response[2])
    require(page["accountId"] == grant["accountId"] and page["highWater"] == str(high_water),
            "snapshot account and high-water")
    require((page["nextPage"] is None) != (page["resumeCursor"] is None),
            "continuation and resume cursor must be exclusive")
    for session in page["sessions"]:
        require(session["accountId"] == grant["accountId"] and
                hashlib.sha256(session["text"].encode("utf-8")).hexdigest() == session["textSha256"],
                "snapshot exact original checksum")
    return page


def fresh_process_page(executable, grant, page_token, high_water):
    # The executable starts independent Warp and DB connections without reset.
    # No state is copied from the original application; only the token and
    # already-authorized synthetic credential are presented by this test client.
    with subprocess.Popen([executable, "--snapshot-restart"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as child:
        try:
            require(bool(select.select([child.stdout], [], [], 5)[0]), "fresh server startup timeout")
            new_port = int(child.stdout.readline().strip())
            page = verified_page(snapshot(new_port, grant, page_token), grant, high_water)
            child.stdin.write("stop\n")
            child.stdin.flush()
            _, _ = child.communicate(timeout=10)
            require(child.returncode == 0, "fresh server shutdown")
            return page
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=5)


def abort_page_then_retry(port, grant, token, high_water):
    target = "/api/v1/sync/snapshot?" + urlencode({"page": token})
    with contextlib.closing(socket.create_connection(("127.0.0.1", port), timeout=5)) as peer:
        headers = (f"GET {target} HTTP/1.1\r\nHost: minimaltype-backend.invalid\r\n"
                   f"Authorization: Bearer {grant['accessToken']}\r\n"
                   f"X-Expected-Account: {grant['accountId']}\r\nConnection: close\r\n\r\n")
        peer.sendall(headers.encode())
        require(b"200" in peer.recv(4096).split(b"\r\n", 1)[0], "partial page response status")
        # Intentionally abandon the remainder of the multi-megabyte response.
    deadline = time.monotonic() + 6
    while time.monotonic() < deadline:
        response = snapshot(port, grant, token)
        if response[0] == 200:
            return verified_page(response, grant, high_water)
        error(response, 503, "temporarily_unavailable")
        time.sleep(0.1)
    raise AssertionError("snapshot response lane did not recover after an abandoned page")


def run_snapshot(port, grant, other, executable):
    account = grant["accountId"]
    error(snapshot(port, grant), 403, "cloud_not_entitled")
    free_response = export_snapshot(port, grant)
    require(free_response[0] == 200, "owner export expected HTTP 200, got " + str(free_response[0]))
    free_export = verified_page(free_response, grant, 0)
    require(free_export["sessions"] == [] and free_export["resumeCursor"], "empty owner export")
    error(pull(port, grant, free_export["resumeCursor"]), 403, "cloud_not_entitled")
    explicit_entitlement(account)
    empty = verified_page(snapshot(port, grant), grant, 0)
    require(empty["sessions"] == [] and empty["resumeCursor"], "empty recovery")
    payloads = []
    for number in range(1, 105):
        payload = archive_payload()
        payload["sessionId"] = f"00000000-0000-4000-8000-{number:012d}"
        if number >= 103:
            payload["text"] = ("\x00" * 1_500_000) + " ä 🪶 "
        require(archive(port, grant, payload)[0] == 201, "snapshot fixture archive")
        payloads.append(payload)
    later_id = payloads[100]["sessionId"]
    db_query("UPDATE genesis.session_state SET title='frozen title',tags=ARRAY['remember'],status='revised',revision=2 "
             "WHERE owner_id='" + account + "' AND session_id='" + later_id + "'")
    first = verified_page(snapshot(port, grant), grant, 104)
    require(len(first["sessions"]) == 100 and first["nextPage"], "count-bounded first page")
    require(verified_page(snapshot(port, grant), grant, 104) == first, "initial snapshot retry")
    page_token = first["nextPage"]
    late = archive_payload()
    require(archive(port, grant, late)[0] == 201, "late archive during recovery")
    # Deliberate direct synthetic lifecycle fixture change; metadata product
    # operations are not enabled. The frozen manifest must not read live state.
    db_query("UPDATE genesis.session_state SET title='new title',tags=ARRAY['new'],status='final',revision=3,"
             "trashed_at=clock_timestamp() WHERE owner_id='" + account + "' AND session_id='" + later_id + "'")
    second = fresh_process_page(executable, grant, page_token, 104)
    require(second["snapshotId"] == first["snapshotId"] and second["epoch"] == first["epoch"],
            "fresh server recovered a different manifest")
    require(len(second["sessions"]) == 3 and second["nextPage"], "byte cap did not split large originals")
    require(second["sessions"][0]["metadata"] == {"title": "frozen title", "tags": ["remember"], "status": "revised"}
            and second["sessions"][0]["trashedAt"] is None and second["sessions"][0]["lifecycleRevision"] == "2",
            "snapshot leaked live mutable state")
    require(verified_page(snapshot(port, grant, page_token), grant, 104) == second, "lost-page response retry")
    last_token = second["nextPage"]
    last = abort_page_then_retry(port, grant, last_token, 104)
    require(len(last["sessions"]) == 1 and last["nextPage"] is None, "final continuation")
    recovered = first["sessions"] + second["sessions"] + last["sessions"]
    require([s["sessionId"] for s in recovered] == [p["sessionId"] for p in payloads], "full deterministic order")
    require(all(s["text"].encode("utf-8") == p["text"].encode("utf-8") for s, p in zip(recovered, payloads)),
            "recovered original bytes differ")
    delta_response = pull(port, grant, last["resumeCursor"], 500)
    require(delta_response[0] == 200, "resume delta")
    delta = json.loads(delta_response[2])
    require(delta["afterSequence"] == "104" and delta["highWater"] == "105" and
            [event["sessionId"] for event in delta["changes"]] == [late["sessionId"]],
            "post-snapshot delta lost a late archive")
    print("PASS 104 exact originals, 100 count cap, 16 MiB byte cap, frozen metadata, fresh backend process, retry and delta")
    error(snapshot(port, other, page_token), 410, "cursor_expired")
    error(snapshot(port, grant, page_token[:-1] + ("A" if page_token[-1] != "A" else "B")), 410, "cursor_expired")
    error(snapshot(port, grant, last["resumeCursor"]), 410, "cursor_expired")
    error(pull(port, grant, page_token), 410, "cursor_expired")
    error(wire("GET", port, "sync/snapshot"), 401, "unauthenticated")
    error(wire("GET", port, "sync/snapshot", grant, expected=other["accountId"]), 403, "forbidden")
    for query in ("page=", "page=x&page=y", "unknown=1"):
        error(wire("GET", port, "sync/snapshot?" + query, grant, expected=account), 400, "validation_error")

    # Explicit synthetic damage: a missing manifest reference / wrong digest or
    # purged original must never silently yield a successful final cursor.
    snapshot_id = first["snapshotId"]
    final_id = payloads[-1]["sessionId"]
    db_query("UPDATE genesis.sync_snapshot_items SET state_at_snapshot=jsonb_set(state_at_snapshot,'{tags}','[123]'::jsonb) "
             "WHERE owner_id='" + account + "' AND snapshot_id='" + snapshot_id + "' AND ordinal=100")
    error(snapshot(port, grant, page_token), 503, "temporarily_unavailable")
    db_query("UPDATE genesis.sync_snapshot_items SET state_at_snapshot=jsonb_set(state_at_snapshot,'{tags}',to_jsonb(ARRAY['remember'])) "
             "WHERE owner_id='" + account + "' AND snapshot_id='" + snapshot_id + "' AND ordinal=100")
    damaged_id = payloads[100]["sessionId"]
    original = payloads[100]["text"]
    db_query("UPDATE genesis.originals SET original_utf8=convert_to('damage','UTF8'),utf16_units=6 "
             "WHERE owner_id='" + account + "' AND session_id='" + damaged_id + "'")
    error(snapshot(port, grant, page_token), 503, "temporarily_unavailable")
    restoration_hex = original.encode("utf-8").hex()
    original_units = len(original.encode("utf-16-le")) // 2
    db_query("UPDATE genesis.originals SET original_utf8=decode('" + restoration_hex + "','hex'),utf16_units="
             + str(original_units) + " WHERE owner_id='" + account + "' AND session_id='" + damaged_id + "'")
    require(verified_page(snapshot(port, grant, page_token), grant, 104) == second, "exact restored synthetic original")
    db_query("INSERT INTO genesis.purged_sessions(owner_id,session_id) VALUES ('" + account + "','" + final_id + "')")
    error(snapshot(port, grant, last_token), 503, "temporarily_unavailable")
    db_query("DELETE FROM genesis.purged_sessions WHERE owner_id='" + account + "' AND session_id='" + final_id + "'")
    db_query("UPDATE genesis.sync_snapshot_items SET state_at_snapshot=jsonb_set(state_at_snapshot,'{digest}',to_jsonb(repeat('0',64))) "
             "WHERE owner_id='" + account + "' AND snapshot_id='" + snapshot_id + "' AND ordinal=103")
    error(snapshot(port, grant, last_token), 503, "temporarily_unavailable")
    db_query("DELETE FROM genesis.sync_snapshot_items WHERE owner_id='" + account + "' AND snapshot_id='" + snapshot_id + "' AND ordinal=103")
    error(snapshot(port, grant, last_token), 503, "temporarily_unavailable")
    db_query("UPDATE genesis.sync_snapshots SET expires_at=clock_timestamp()-interval '1 second' WHERE snapshot_id='" + snapshot_id + "'")
    error(snapshot(port, grant, last_token), 410, "cursor_expired")
    # Expired manifests are boundedly removed; active others remain, originals
    # are unaffected. Verify all 105 are still present after cleanup.
    refreshed = verified_page(snapshot(port, grant), grant, 105)
    require(refreshed["snapshotId"] != snapshot_id, "expired manifest reused")
    require(db_query("SELECT count(*) FROM genesis.sync_snapshots WHERE snapshot_id='" + snapshot_id + "'") == "0",
            "expired manifest not pruned")
    require(db_query("SELECT count(*) FROM genesis.originals WHERE owner_id='" + account + "'") == "105",
            "snapshot cleanup removed originals")
    db_query("UPDATE genesis.accounts SET sync_epoch=gen_random_uuid() WHERE owner_id='" + account + "'")
    error(snapshot(port, grant, refreshed["nextPage"]), 410, "cursor_expired")
    print("PASS cross-account and cross-purpose token denial, damaged original and manifest fail closed, expiry cleanup, stale epoch")

    # A fresh export after entitlement expiry uses the existing owner-bound
    # manifest machinery, not a paid sync or write capability.
    db_query("UPDATE genesis.entitlements SET valid_until=clock_timestamp()-interval '1 second' "
             "WHERE owner_id='" + account + "' AND entitlement='cloud_sync'")
    error(snapshot(port, grant), 403, "cloud_not_entitled")
    error(archive(port, grant, archive_payload()), 403, "cloud_not_entitled")
    exported = verified_page(export_snapshot(port, grant), grant, 105)
    export_identity = (exported["snapshotId"], exported["epoch"], exported["highWater"])
    require(exported["nextPage"] is not None, "multi-page retained export")
    error(export_snapshot(port, other, exported["nextPage"]), 410, "cursor_expired")
    error(wire("GET", port, "export/snapshot"), 401, "unauthenticated")
    error(wire("GET", port, "export/snapshot", grant, expected=other["accountId"]), 403, "forbidden")
    error(wire("GET", port, "export/snapshot?page=x&page=y", grant, expected=account), 400, "validation_error")
    all_exported = list(exported["sessions"])
    for _ in range(5):
        if exported["nextPage"] is None:
            break
        continuation = exported["nextPage"]
        error(snapshot(port, grant, continuation), 403, "cloud_not_entitled")
        exported = verified_page(export_snapshot(port, grant, continuation), grant, 105)
        require((exported["snapshotId"], exported["epoch"], exported["highWater"]) == export_identity,
                "export manifest changed")
        all_exported.extend(exported["sessions"])
    require(exported["nextPage"] is None and exported["resumeCursor"], "export never completed")
    expected_text = {payload["sessionId"]: payload["text"] for payload in payloads + [late]}
    require(len(all_exported) == len(expected_text) and
            {session["sessionId"]: session["text"] for session in all_exported} == expected_text,
            "retained export lost or changed original")
    exported_trashed = next(session for session in all_exported if session["sessionId"] == later_id)
    require(exported_trashed["trashedAt"] is not None and exported_trashed["metadata"]["title"] == "new title",
            "retained export lost current trash state")
    error(pull(port, grant, exported["resumeCursor"]), 403, "cloud_not_entitled")
    require(db_query("SELECT count(*) FROM genesis.originals WHERE owner_id='" + account + "'") == "105",
            "export or denied write changed original count")
    print("PASS complete retained archive export after entitlement expiry, isolated owner, paid sync/write denied")
    # Keep the existing independent oversized synchronization fixture active.
    db_query("UPDATE genesis.entitlements SET valid_until=clock_timestamp()+interval '1 day' "
             "WHERE owner_id='" + account + "' AND entitlement='cloud_sync'")
    # More than 50,000 synthetic originals: no unbounded materialization and no
    # successful partial snapshot. Bulk fixture only, not a product write path.
    db_query("UPDATE genesis.sync_snapshots SET expires_at=clock_timestamp()-interval '1 second' WHERE owner_id='" + account + "'")
    def append_bulk_fixture(first, last, large_tags=False):
        db_query("INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq) "
                 "SELECT '" + account + "',md5('snapshot-cap-'||n::text)::uuid,1,clock_timestamp(),convert_to('x','UTF8'),1,105+n "
                 f"FROM generate_series({first},{last}) AS n")
        tags = "array_fill(repeat('x',256),ARRAY[100])" if large_tags else "ARRAY[]::text[]"
        db_query("INSERT INTO genesis.session_state(owner_id,session_id,revision,tags) "
                 "SELECT owner_id,session_id,1," + tags + " FROM genesis.originals WHERE owner_id='" + account + "' "
                 f"AND archive_seq BETWEEN {105 + first} AND {105 + last}")
        db_query("UPDATE genesis.accounts SET sync_seq=" + str(105+last) + " WHERE owner_id='" + account + "'")

    append_bulk_fixture(1, 500, large_tags=True)
    error(snapshot(port, grant), 413, "text_too_large")
    require(db_query("SELECT count(*) FROM genesis.sync_snapshots WHERE owner_id='" + account + "' AND expires_at>clock_timestamp()") == "0",
            "oversized metadata manifest inserted partial state")
    print("PASS conservative manifest metadata byte budget rejects oversized snapshot")
    db_query("UPDATE genesis.session_state SET tags=ARRAY[]::text[] WHERE owner_id='" + account + "'")
    append_bulk_fixture(501, 50000)
    error(snapshot(port, grant), 413, "text_too_large")
    require(db_query("SELECT count(*) FROM genesis.sync_snapshots WHERE owner_id='" + account + "' AND expires_at>clock_timestamp()") == "0",
            "oversized manifest inserted partial state")
    print("PASS 50,105-session synthetic archive rejected without partial manifest or truncation")
