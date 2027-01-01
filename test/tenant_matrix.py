"""100-owner isolation matrix for the existing disposable *ordinary* auth lab.

This is not hosted Alpha enrollment, production WebAuthn, or a concurrent-load
benchmark. Synthetic accounts and token fingerprints are provisioned by the
existing disposable test administrator; actual restricted token lookup, HTTP
routing, transaction context, RLS, receipts and cursor verification follow
normal private API paths. No runtime/migration/grant changes.
"""
from datetime import datetime, timedelta, timezone
import hashlib
import secrets
import subprocess
import time
import uuid

from archive_http import (
    account_summary, archive, archive_payload, load, verify_original, wire,
)
from http_support import PSQL, db_query, error, require, validate_schema
from snapshot_http import export_snapshot, snapshot, verified_page
from sync_http import page, pull


OWNER_COUNT = 100
MARKER = "GENESIS_SYNTHETIC_LAB_ONLY"


def instant(moment):
    return moment.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def fixture_grants():
    # Fixed local endpoint and actual synthetic marker, checked again inside
    # the transaction before creating any fixture. No raw bearer in SQL/logs.
    require(db_query("SELECT marker FROM public.lab_marker") == MARKER, "not synthetic tenant lab")
    start = datetime.now(timezone.utc)
    issued, expires = instant(start), instant(start + timedelta(hours=168))
    grants = [
        {"accountId": str(uuid.uuid4()), "accessToken": secrets.token_urlsafe(48),
         "expiresAt": expires}
        for _ in range(OWNER_COUNT)
    ]
    owners = ",".join("('" + g["accountId"] + "')" for g in grants)
    sessions = ",".join(
        " (decode('" + hashlib.sha256(g["accessToken"].encode("ascii")).hexdigest()
        + "','hex'), '" + g["accountId"] + "',gen_random_uuid(),'"
        + issued + "','" + expires + "','" + issued + "')"
        for g in grants
    )
    entitlements = ",".join(
        "('" + g["accountId"] + "','cloud_sync',clock_timestamp()+interval '1 day')"
        for g in grants
    )
    db_query(
        "BEGIN; DO $$ BEGIN IF current_database() <> 'mt_genesis_lab' OR "
        "(SELECT count(*) FROM public.lab_marker WHERE marker='" + MARKER + "') <> 1 "
        "THEN RAISE EXCEPTION 'not synthetic tenant lab'; END IF; END $$;"
        "INSERT INTO genesis.accounts(owner_id) VALUES " + owners + ";"
        "INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,"
        "expires_at,last_seen_at) VALUES " + sessions + ";"
        "INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until) VALUES "
        + entitlements + ";COMMIT;"
    )
    require(len({g["accountId"] for g in grants}) == OWNER_COUNT, "distinct fixture owners")
    require(len({g["accessToken"] for g in grants}) == OWNER_COUNT, "distinct synthetic credentials")
    return grants


def record_original(port, grant, payload):
    response = archive(port, grant, payload)
    require(response[0] == 201, "tenant archive did not create an original")
    receipt = validate_schema(response[2], "archive-receipt.json")
    require(receipt["accountId"] == grant["accountId"]
            and receipt["sessionId"] == payload["sessionId"]
            and receipt["operationId"] == payload["operationId"]
            and receipt["textSha256"] == digest(payload), "tenant receipt identity/hash")
    verify_original(port, grant, payload, receipt)
    return receipt


def digest(payload):
    return hashlib.sha256(payload["text"].encode("utf-8")).hexdigest()


def originals_for_owner(port, grant, payloads, reader):
    all_sessions = []
    first = verified_page(reader(port, grant), grant, len(payloads))
    current = first
    all_sessions.extend(current["sessions"])
    # Fixture has either 2 or 101 originals. Bound the number of pages, and
    # ensure none disappear or cross account scope at a page boundary.
    for _ in range(2):
        token = current["nextPage"]
        if token is None:
            break
        current = verified_page(reader(port, grant, token), grant, len(payloads))
        all_sessions.extend(current["sessions"])
    require(current["nextPage"] is None and current["resumeCursor"] is not None,
            "tenant snapshot did not finish")
    observed = {s["sessionId"]: (s["text"], s["textSha256"]) for s in all_sessions}
    expected = {p["sessionId"]: (p["text"], digest(p)) for p in payloads}
    require(len(all_sessions) == len(observed) == len(expected) and observed == expected,
            "tenant snapshot missing, duplicate or wrong original")
    return first["nextPage"]


def verify_snapshot_token_donors(port, grants, payload_groups, snapshot_tokens):
    # Prove the actual donor continuation is still valid, including through
    # export, before and after the rejection matrix. Otherwise an expired
    # token could return 410 for everybody and create a false isolation pass.
    for index in (0, 1):
        donor, payloads, token = grants[index], payload_groups[index], snapshot_tokens[index]
        tail = max(payloads, key=lambda p: p["sessionId"])
        for reader in (snapshot, export_snapshot):
            result = verified_page(reader(port, donor, token), donor, len(payloads))
            require(result["nextPage"] is None and result["resumeCursor"] is not None
                    and len(result["sessions"]) == 1, "donor continuation no longer live")
            original = result["sessions"][0]
            require(original["sessionId"] == tail["sessionId"] and original["text"] == tail["text"]
                    and original["textSha256"] == digest(tail), "donor continuation wrong original")


def role_query(role, sql, denied=False):
    # These are actual constrained database logins, never the administrator.
    # Do not issue a real mutating command even in the negative privilege
    # checks: use LIMIT 0 / WHERE false.
    require(role in ("mt_app", "mt_auth"), "unexpected synthetic role")
    argv = [PSQL, "-X", "-qAt", "-h", "127.0.0.1", "-p", "58717", "-U", role,
            "-d", "mt_genesis_lab", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose"]
    marker = subprocess.run(argv + ["-c", "SELECT marker FROM public.lab_marker"],
                            capture_output=True, text=True, check=True)
    require(marker.stdout.strip() == MARKER, "not synthetic DB role endpoint")
    result = subprocess.run(argv + ["-c", sql], capture_output=True, text=True)
    if denied:
        require(result.returncode != 0 and "42501" in result.stderr, "role privilege unexpectedly allowed")
    else:
        require(result.returncode == 0, "restricted role verification failed")
    return result.stdout.strip()


def verify_role_boundaries(grants, payload_groups):
    first, second = grants[0]["accountId"], grants[2]["accountId"]
    first_count, second_count = len(payload_groups[0]), len(payload_groups[2])
    # Deliberately use the real app role *as the trusted application* to set
    # a transaction-local owner. This proves policy and GUC reset, NOT a
    # sandbox against arbitrary SQL execution by a compromised runtime.
    observed = role_query(
        "mt_app",
        "SELECT count(*) FROM genesis.originals;"
        "BEGIN; SET LOCAL app.owner_id='" + first + "';"
        "SELECT count(*) FROM genesis.originals;"
        "SELECT count(*) FROM genesis.originals WHERE owner_id='" + second + "';"
        "ROLLBACK; SELECT count(*) FROM genesis.originals;"
        "BEGIN; SET LOCAL app.owner_id='" + second + "';"
        "SELECT count(*) FROM genesis.originals;"
        "SELECT count(*) FROM genesis.originals WHERE owner_id='" + first + "';"
        "COMMIT; SELECT count(*) FROM genesis.originals;"
    ).splitlines()
    require(observed == ["0", str(first_count), "0", "0", str(second_count), "0", "0"],
            "transaction owner context persisted after rollback or commit")
    role_query("mt_app", "UPDATE genesis.originals SET original_utf8=original_utf8 WHERE false", denied=True)
    role_query("mt_app", "DELETE FROM genesis.originals WHERE false", denied=True)
    role_query("mt_app", "SELECT token_hash FROM genesis.auth_sessions LIMIT 0", denied=True)
    role_query("mt_auth", "SELECT original_utf8 FROM genesis.originals LIMIT 0", denied=True)
    role_query("mt_auth", "SELECT receipt FROM genesis.operation_receipts LIMIT 0", denied=True)


def verify_independent_manifest(grants, payload_groups):
    owner_list = ",".join("'" + g["accountId"] + "'" for g in grants)
    where = " WHERE owner_id IN (" + owner_list + ")"
    expected_originals = sorted(
        g["accountId"] + "|" + p["sessionId"] + "|" + digest(p)
        for g, group in zip(grants, payload_groups) for p in group
    )
    observed_originals = sorted(db_query(
        "SELECT owner_id,session_id,encode(original_sha256,'hex') FROM genesis.originals" + where
    ).splitlines())
    require(observed_originals == expected_originals, "independent original manifest differs")
    expected_receipts = sorted(
        g["accountId"] + "|" + p["operationId"] + "|" + p["sessionId"] + "|" + digest(p)
        for g, group in zip(grants, payload_groups) for p in group
    )
    observed_receipts = sorted(db_query(
        "SELECT owner_id,operation_id,session_id,receipt->>'textSha256' "
        "FROM genesis.operation_receipts" + where
    ).splitlines())
    require(observed_receipts == expected_receipts, "independent receipt manifest differs")
    expected_counts = sorted(g["accountId"] + "|" + str(len(group))
                             for g, group in zip(grants, payload_groups))
    observed_counts = sorted(db_query(
        "SELECT owner_id,sync_seq FROM genesis.accounts" + where
    ).splitlines())
    require(observed_counts == expected_counts, "tenant counters differ after attempted foreign writes")
    change_counts = sorted(db_query(
        "SELECT owner_id,count(*) FROM genesis.changes" + where + " GROUP BY owner_id"
    ).splitlines())
    require(change_counts == expected_counts, "tenant change counts differ")


def run_tenant_matrix(port):
    started_at = time.monotonic()
    grants = fixture_grants()
    shared_session, shared_operation = str(uuid.uuid4()), str(uuid.uuid4())
    payload_groups, receipt_groups = [], []
    for index, grant in enumerate(grants):
        require(account_summary(port, grant)["entitlements"] == ["cloud_sync"], "fixture entitlement")
        shared = dict(archive_payload(shared_operation), sessionId=shared_session,
                      text=f"Synthetic tenant {index}: original A\r\nA\u0308 🪶 \x00 ")
        unique = dict(archive_payload(), text=f"Synthetic tenant {index}: original B")
        payloads = [shared, unique]
        # Two tenants have an actual multi-page manifest. Every attacker,
        # including either of these two, can present another owner's token.
        if index < 2:
            payloads += [dict(archive_payload(), text=f"Synthetic tenant {index}: page {n}")
                         for n in range(99)]
        receipts = [record_original(port, grant, p) for p in payloads]
        payload_groups.append(payloads)
        receipt_groups.append(receipts)
    require(len({group[0]["textSha256"] for group in receipt_groups}) == OWNER_COUNT,
            "identical IDs did not retain tenant-specific content")

    delta_tokens, snapshot_tokens = [], []
    for grant, payloads in zip(grants, payload_groups):
        delta = page(pull(port, grant, limit=500), grant, 0, len(payloads), payloads, False)
        delta_tokens.append(delta["nextCursor"])
        token = originals_for_owner(port, grant, payloads, snapshot)
        originals_for_owner(port, grant, payloads, export_snapshot)
        snapshot_tokens.append(token)
    require(snapshot_tokens[0] is not None and snapshot_tokens[1] is not None,
            "foreign snapshot page token fixture unavailable")
    verify_snapshot_token_donors(port, grants, payload_groups, snapshot_tokens)

    for index, grant in enumerate(grants):
        victim = (index + 1) % OWNER_COUNT
        foreign = grants[victim]
        own_shared = payload_groups[index][0]
        foreign_unique = payload_groups[victim][1]

        # A foreign expected account is never authority; unknown foreign
        # resource IDs scoped to the current account reveal no record.
        error(archive(port, grant, foreign_unique, expected=foreign["accountId"]), 403, "forbidden")
        error(load(port, grant, foreign_unique["sessionId"], foreign["accountId"]), 403, "forbidden")
        error(load(port, grant, foreign_unique["sessionId"]), 404, "not_found")
        error(archive(port, grant, own_shared, operation=foreign_unique["operationId"]),
              400, "validation_error")
        error(archive(port, grant, dict(own_shared, text=payload_groups[victim][0]["text"])),
              409, "operation_conflict")
        error(pull(port, grant, delta_tokens[victim]), 410, "cursor_expired")
        error(wire("GET", port, "sync/pull", grant, expected=foreign["accountId"]), 403, "forbidden")
        error(wire("GET", port, "export/snapshot", grant, expected=foreign["accountId"]), 403, "forbidden")
        error(wire("POST", port, "auth/logout", grant, expected=foreign["accountId"]), 403, "forbidden")
        foreign_page = snapshot_tokens[1 if index == 0 else 0]
        error(snapshot(port, grant, foreign_page), 410, "cursor_expired")
        error(export_snapshot(port, grant, foreign_page), 410, "cursor_expired")
        error(pull(port, grant, foreign_page), 410, "cursor_expired")

        # Alternate identities through the actual existing application slots
        # immediately after a rejected request. Both valid owner receipts must
        # still correspond to the same owner even with identical IDs.
        verify_original(port, foreign, payload_groups[victim][0], receipt_groups[victim][0])
        replay = archive(port, grant, own_shared)
        require(replay[0] == 200 and validate_schema(replay[2], "archive-receipt.json")
                == receipt_groups[index][0], "receipt reused across owners")
        verify_original(port, grant, own_shared, receipt_groups[index][0])

    verify_snapshot_token_donors(port, grants, payload_groups, snapshot_tokens)
    for grant, payloads, cursor in zip(grants, payload_groups, delta_tokens):
        page(pull(port, grant, cursor), grant, len(payloads), len(payloads), [], False)

    # The existing synthetic receipt trigger fails after original insertion.
    # Prove a real transactional storage rollback and subsequent different
    # owner success, not only an early validation failure.
    failing = archive_payload("11111111-1111-4111-8111-000000000999")
    error(archive(port, grants[0], failing), 503, "temporarily_unavailable")
    error(load(port, grants[0], failing["sessionId"]), 404, "not_found")
    verify_original(port, grants[1], payload_groups[1][0], receipt_groups[1][0])
    require(wire("POST", port, "auth/logout", grants[0], expected=grants[0]["accountId"])[0] == 204,
            "targeted logout fixture failed")
    error(wire("GET", port, "account", grants[0]), 401, "unauthenticated")
    verify_original(port, grants[1], payload_groups[1][0], receipt_groups[1][0])
    verify_role_boundaries(grants, payload_groups)
    verify_independent_manifest(grants, payload_groups)
    total = sum(len(group) for group in payload_groups)
    print(f"PASS TENANT-03: {OWNER_COUNT} distinct ordinary synthetic owners; "
          f"{total} exact originals and receipts; 900 cross-scope + 300 protocol/conflict probes; "
          "100 live delta cursors and two live snapshot donors verified; "
          "role privilege denials, transaction owner reset and receipt rollback verified; "
          f"elapsed {time.monotonic() - started_at:.2f}s (not a benchmark); "
          "no hosted Alpha enrollment or concurrent-capacity claim")
