"""Actual separate PostgreSQL connection races for disabled initial onboarding.

Runs only against the existing fixed, disposable migration laboratory.
All identities, keys and token digests here are inert synthetic fixtures.
No public transport, signature verification, capacity claim or real data.
"""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
import select
import subprocess
import threading
import time
import uuid

from http_support import ADMIN, PSQL, db_query, require


MARKER = "GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY"
ARGV = [PSQL, "-X", "-qAt", "-F", "|", "-h", "127.0.0.1", "-p", "58717",
        "-U", ADMIN, "-d", "mt_genesis_lab", "-v", "ON_ERROR_STOP=1"]
API_ROLE = "SET ROLE genesis_prod_identity_api; "


def digest(label):
    return hashlib.sha256(("synthetic-prod-onboard-" + label).encode("ascii")).hexdigest()


def binary(value):
    # All arguments are generated hex from this synthetic fixture.
    require(len(value) % 2 == 0 and all(c in "0123456789abcdef" for c in value), "invalid fixture hex")
    return "decode('" + value + "','hex')"


def seed_owner(lifetime_seconds=120):
    owner = str(uuid.uuid4())
    fixture = {
        "owner": owner,
        "handle": digest(owner + "-handle"),
        "grant": digest(owner + "-grant"),
        "challenge": digest(owner + "-challenge"),
        "binding": digest(owner + "-binding"),
        "credential": uuid.uuid4().hex,
    }
    # Re-check the marker in the actual seed transaction before writes.
    db_query(
        "BEGIN; DO $$ BEGIN IF current_database() <> 'mt_genesis_lab' OR "
        "host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' OR "
        "(SELECT count(*) FROM public.genesis_migration_lab_marker WHERE marker='" + MARKER + "') <> 1 "
        "THEN RAISE EXCEPTION 'not synthetic migration lab'; END IF; END $$;"
        "INSERT INTO genesis.accounts(owner_id) VALUES ('" + owner + "');"
        "INSERT INTO genesis.prod_user_handles(owner_id,user_handle) VALUES ('"
        + owner + "'," + binary(fixture["handle"]) + ");"
        "INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at) VALUES ('"
        + owner + "'," + binary(fixture["grant"]) + ",clock_timestamp(),"
        "clock_timestamp()+interval '" + str(lifetime_seconds) + " seconds');COMMIT;"
    )
    return fixture


def api_query(sql):
    result = subprocess.run(ARGV + ["-c", API_ROLE + sql], capture_output=True, text=True, timeout=10)
    require(result.returncode == 0, "scoped onboarding SQL failed")
    return result.stdout.strip()


def issue(fixture):
    args = ",".join(binary(fixture[key]) for key in ("grant", "challenge", "binding"))
    observed = api_query(
        "SELECT account_id::text,encode(user_handle,'hex') "
        "FROM genesis.prod_issue_initial_onboarding_challenge(" + args + ",1)"
    )
    require(observed == fixture["owner"] + "|" + fixture["handle"], "onboarding race ticket owner")


def complete_sql(fixture, token):
    args = ",".join(binary(fixture[key]) for key in ("grant", "challenge", "binding"))
    return (
        "SELECT account_id::text FROM genesis.prod_complete_verified_initial_onboarding("
        + args + ",1," + binary(fixture["handle"]) + "," + binary(fixture["credential"])
        + ",decode('abcd','hex'),-7,0,true,true," + binary(token) + ")"
    )


def simultaneous_completion():
    fixture = seed_owner()
    issue(fixture)
    tokens = [digest(fixture["owner"] + "-race-1"), digest(fixture["owner"] + "-race-2")]
    start = threading.Barrier(2)

    def complete(token):
        start.wait(timeout=3)
        return api_query(complete_sql(fixture, token))

    with ThreadPoolExecutor(max_workers=2) as workers:
        outcomes = list(workers.map(complete, tokens))
    require(sorted(outcomes) == ["", fixture["owner"]], "same challenge did not issue exactly one grant")
    winner = tokens[outcomes.index(fixture["owner"])]
    loser = tokens[1 - outcomes.index(fixture["owner"])]
    owner = "'" + fixture["owner"] + "'"
    result = db_query(
        "SELECT (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id=" + owner
        + " AND credential_id=" + binary(fixture["credential"]) + "),"
        "(SELECT count(*) FROM genesis.prod_session_grants WHERE owner_id=" + owner
        + " AND token_hash=" + binary(winner) + "),"
        "(SELECT count(*) FROM genesis.auth_sessions WHERE token_hash=" + binary(loser) + "),"
        "(SELECT count(*) FROM genesis.prod_onboarding_grants WHERE owner_id=" + owner
        + " AND consumed_at IS NOT NULL),"
        "(SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash=" + binary(fixture["challenge"])
        + " AND used_at IS NOT NULL AND attempt_count=1)"
    )
    require(result == "1|1|0|1|1", "same challenge race left conflicting or partial grants")
    print("PASS onboarding concurrent separate connections: one credential, one fresh grant, one consumption")


def no_effect_after_expiry(fixture, token):
    owner = "'" + fixture["owner"] + "'"
    observed = db_query(
        "SELECT (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id=" + owner
        + " OR credential_id=" + binary(fixture["credential"]) + "),"
        "(SELECT count(*) FROM genesis.auth_sessions WHERE token_hash=" + binary(token) + "),"
        "(SELECT count(*) FROM genesis.prod_session_grants WHERE token_hash=" + binary(token) + "),"
        "(SELECT count(*) FROM genesis.prod_onboarding_grants WHERE owner_id=" + owner
        + " AND consumed_at IS NOT NULL),"
        "(SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash=" + binary(fixture["challenge"])
        + " AND (used_at IS NOT NULL OR attempt_count<>0))"
    )
    require(observed == "0|0|0|0|0", "expired blocked completion left credential, token or consumption")


def expire_during_unique_wait(resource):
    require(resource in ("credential", "session"), "unexpected fixture wait kind")
    # A true uncommitted conflicting insert must hold the unique index. When
    # it rolls back AFTER the ticket expires, the awaiting transaction would
    # otherwise succeed with stale time captured before its INSERT.
    competing = seed_owner()
    fixture = seed_owner(lifetime_seconds=12)
    issue(fixture)
    token = digest(fixture["owner"] + "-blocked-" + resource)
    if resource == "credential":
        conflict = (
            "INSERT INTO genesis.prod_credentials(owner_id,credential_id,public_key_cose,algorithm,"
            "sign_count,backup_eligible,backup_state) VALUES ('" + competing["owner"]
            + "'," + binary(fixture["credential"]) + ",decode('cccc','hex'),-7,0,true,true);"
        )
    else:
        conflict = (
            "INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at) "
            "VALUES (" + binary(token) + ",'" + competing["owner"]
            + "',gen_random_uuid(),clock_timestamp(),clock_timestamp()+interval '168 hours',clock_timestamp());"
        )

    blocker = subprocess.Popen(ARGV, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, text=True)
    waiting = None
    try:
        blocker.stdin.write("BEGIN;\n" + conflict + "\nSELECT pg_backend_pid()::text||'|HOLD_READY';\n")
        blocker.stdin.flush()
        require(bool(select.select([blocker.stdout], [], [], 5)[0]), "conflicting fixture did not hold")
        held = blocker.stdout.readline().strip().split("|")
        require(len(held) == 2 and held[0].isdigit() and held[1] == "HOLD_READY", "conflicting fixture insert failed")
        blocker_pid = int(held[0])
        app_name = "mt-prod-onboard-wait-" + uuid.uuid4().hex[:12]
        env = dict(os.environ, PGAPPNAME=app_name)
        waiting = subprocess.Popen(ARGV + ["-c", API_ROLE + complete_sql(fixture, token)],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            require(waiting.poll() is None, "completion returned before the lock was observed")
            blocked = db_query(
                "SELECT EXISTS(SELECT 1 FROM pg_stat_activity WHERE application_name='"
                + app_name + "' AND wait_event_type='Lock' AND wait_event='transactionid' AND "
                + str(blocker_pid) + "=ANY(pg_blocking_pids(pid)))"
            )
            if blocked == "t":
                break
            time.sleep(0.03)
        else:
            raise AssertionError("real unique-index lock wait not observed")

        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            require(waiting.poll() is None, "completion escaped the held lock")
            expired = db_query(
                "SELECT clock_timestamp() >= expires_at FROM genesis.prod_ceremonies WHERE challenge_hash="
                + binary(fixture["challenge"])
            )
            if expired == "t":
                break
            time.sleep(0.05)
        else:
            raise AssertionError("fixture challenge did not expire while blocked")

        blocker.stdin.write("ROLLBACK;\n\\q\n")
        blocker.stdin.flush()
        blocker.communicate(timeout=5)
        require(blocker.returncode == 0, "conflicting fixture did not roll back")
        result, _ = waiting.communicate(timeout=8)
        require(waiting.returncode == 0 and result.strip() == "", "stale blocked completion returned a grant or wrong error")
        no_effect_after_expiry(fixture, token)
        print("PASS onboarding expiry during real " + resource + " uniqueness wait on verified blocker PID: no partial state")
    finally:
        # Only the processes created above; PostgreSQL rolls back abandoned
        # fixture transactions automatically. The surrounding lab owns cleanup.
        for child in (waiting, blocker):
            if child is not None and child.poll() is None:
                child.kill()
                child.communicate(timeout=5)


def run():
    require(db_query("SELECT marker FROM public.genesis_migration_lab_marker") == MARKER,
            "not a disposable migration lab")
    simultaneous_completion()
    expire_during_unique_wait("credential")
    expire_during_unique_wait("session")


if __name__ == "__main__":
    run()
