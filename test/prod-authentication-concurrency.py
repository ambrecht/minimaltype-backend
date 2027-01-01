"""Actual guarded disposable PostgreSQL races for disabled discoverable auth.

Synthetic verified results only, no WebAuthn signature proof/public runtime.
"""
import hashlib
import os
import select
import subprocess
import time
import uuid

from http_support import ADMIN, PSQL, db_query, require

MARKER = "GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY"
ARGV = [PSQL, "-X", "-qAt", "-F", "|", "-h", "127.0.0.1", "-p", "58717",
        "-U", ADMIN, "-d", "mt_genesis_lab", "-v", "ON_ERROR_STOP=1"]
API_ROLE = "SET ROLE genesis_prod_identity_api; "
GUARD = (
    "DO $$ BEGIN IF current_database() <> 'mt_genesis_lab' OR "
    "host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1' OR "
    "(SELECT count(*) FROM public.genesis_migration_lab_marker WHERE marker='" + MARKER + "') <> 1 "
    "THEN RAISE EXCEPTION 'not synthetic migration lab'; END IF; END $$;"
)


def digest(label):
    return hashlib.sha256(("synthetic-prod-auth-" + label).encode("ascii")).hexdigest()


def binary(value):
    require(len(value) % 2 == 0 and all(c in "0123456789abcdef" for c in value), "invalid fixture hex")
    return "decode('" + value + "','hex')"


def seed_owner(counter):
    owner = str(uuid.uuid4())
    fixture = {"owner": owner, "handle": digest(owner + "-handle"), "credential": uuid.uuid4().hex}
    db_query("BEGIN;" + GUARD +
             "INSERT INTO genesis.accounts(owner_id) VALUES ('" + owner + "');"
             "INSERT INTO genesis.prod_user_handles(owner_id,user_handle) VALUES ('" + owner + "',"
             + binary(fixture["handle"]) + ");"
             "INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,"
             "sign_count,backup_eligible,backup_state) VALUES (" + binary(fixture["credential"])
             + ",'" + owner + "',decode('abcd','hex'),-7," + str(counter) + ",true,false);COMMIT;")
    return fixture


def api_query(sql):
    result = subprocess.run(ARGV + ["-c", API_ROLE + sql], capture_output=True, text=True, timeout=10)
    require(result.returncode == 0, "scoped authentication SQL failed")
    return result.stdout.strip()


def new_ticket(label, lifetime=None):
    value = {"ticket": digest(label + "-ticket"), "binding": digest(label + "-binding")}
    if lifetime is None:
        require(api_query(issue_sql(value)) == "t", "anonymous ticket issue failed")
    else:
        db_query("BEGIN;" + GUARD +
                 "INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)"
                 " VALUES (" + binary(value["ticket"]) + "," + binary(value["binding"])
                 + ",'authenticate',1,clock_timestamp(),clock_timestamp()+interval '"
                 + str(lifetime) + " seconds');COMMIT;")
    return value


def issue_sql(ticket):
    return "SELECT genesis.prod_issue_authentication_challenge(" + binary(ticket["ticket"]) + "," + binary(ticket["binding"]) + ",1)"


def complete_sql(owner, ticket, counter, new_counter, token):
    return ("SELECT account_id::text FROM genesis.prod_complete_verified_authentication("
            + binary(ticket["ticket"]) + "," + binary(ticket["binding"]) + ",1,"
            + binary(owner["credential"]) + "," + binary(owner["handle"]) + ","
            + str(counter) + "," + str(new_counter) + ",true,false,true," + binary(token) + ")")


def held_cases(hold_sql, statements, before_release=None, exact_transaction_wait=False, commit_fixture=False):
    """Observe all waiters blocked by actual hold PID or a waiting peer in chain."""
    blocker = subprocess.Popen(ARGV, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, text=True)
    waiting = []
    try:
        blocker.stdin.write("BEGIN;\n" + GUARD + "\n\\o /dev/null\n" + hold_sql + "\n\\o\nSELECT pg_backend_pid()::text||'|HOLD_READY';\n")
        blocker.stdin.flush()
        # SELECT hold may emit a row (or advisory empty line); wait marker.
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if select.select([blocker.stdout], [], [], 0.1)[0]:
                line = blocker.stdout.readline().strip().split("|")
                if len(line) == 2 and line[0].isdigit() and line[1] == "HOLD_READY":
                    blocker_pid = int(line[0])
                    break
            require(blocker.poll() is None, "lock holder stopped before ready")
        else:
            raise AssertionError("actual fixture lock not established")
        names = ["mt-prod-auth-wait-" + uuid.uuid4().hex[:12] for _ in statements]
        for name, statement in zip(names, statements):
            waiting.append(subprocess.Popen(ARGV + ["-c", API_ROLE + statement],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                env=dict(os.environ, PGAPPNAME=name)))
        quoted = ",".join("'" + n + "'" for n in names)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            require(all(p.poll() is None for p in waiting), "contender escaped held lock")
            observed = db_query(
                "WITH contenders AS (SELECT pid,wait_event_type,wait_event,pg_blocking_pids(pid) AS blockers "
                "FROM pg_stat_activity WHERE application_name IN (" + quoted + ")) "
                "SELECT count(*) FROM contenders WHERE wait_event_type='Lock' "
                + ("AND wait_event='transactionid' " if exact_transaction_wait else "") +
                "AND (" + str(blocker_pid) + "=ANY(blockers) OR EXISTS(SELECT 1 FROM contenders peer "
                "WHERE peer.pid=ANY(contenders.blockers) AND peer.pid<>contenders.pid))")
            if observed == str(len(statements)):
                break
            time.sleep(0.03)
        else:
            raise AssertionError("did not observe all real lock waits")
        if before_release:
            before_release(waiting)
        blocker.stdin.write(("COMMIT;" if commit_fixture else "ROLLBACK;") + "\n\\q\n")
        blocker.stdin.flush()
        blocker.communicate(timeout=5)
        require(blocker.returncode == 0, "fixture blocker transaction release failed")
        outcomes = []
        for proc in waiting:
            result, _ = proc.communicate(timeout=10)
            require(proc.returncode == 0, "authentication contender SQL failed")
            outcomes.append(result.strip())
        return outcomes
    finally:
        for proc in waiting + [blocker]:
            if proc.poll() is None:
                proc.kill()
                proc.communicate(timeout=5)


def verify_tokens(tokens, ticket, expected_count):
    quoted = ",".join(binary(t) for t in tokens)
    state = db_query(
        "SELECT (SELECT count(*) FROM genesis.auth_sessions WHERE token_hash IN (" + quoted + ")),"
        "(SELECT count(*) FROM genesis.prod_session_grants WHERE token_hash IN (" + quoted + ")),"
        "(SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash=" + binary(ticket["ticket"])
        + " AND used_at IS NOT NULL AND attempt_count=1 AND owner_id IS NULL)")
    require(state == str(expected_count) + "|" + str(expected_count) + "|1", "partial or multiple grants")


def race_same_anonymous_ticket():
    a, b = seed_owner(0), seed_owner(0)
    ticket = new_ticket(a["owner"] + "-cross-owner")
    tokens = [digest(a["owner"] + "-race"), digest(b["owner"] + "-race")]
    results = held_cases("SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash="
        + binary(ticket["ticket"]) + " FOR UPDATE;",
        [complete_sql(a, ticket, 0, 0, tokens[0]), complete_sql(b, ticket, 0, 0, tokens[1])])
    require(results.count("") == 1 and (results[0] == a["owner"] or results[1] == b["owner"]),
            "cross-owner shared ticket allowed multiple zero-counter grants")
    verify_tokens(tokens, ticket, 1)
    print("PASS discoverable concurrent cross-owner same anonymous ticket: actual lock waits, exactly one zero/zero grant")


def race_stale_counter():
    owner = seed_owner(7)
    a, b = new_ticket(owner["owner"] + "-cas-a"), new_ticket(owner["owner"] + "-cas-b")
    tokens = [digest(owner["owner"] + "-cas-token-a"), digest(owner["owner"] + "-cas-token-b")]
    results = held_cases("SELECT 1 FROM genesis.accounts WHERE owner_id='" + owner["owner"] + "' FOR UPDATE;",
        [complete_sql(owner, a, 7, 8, tokens[0]), complete_sql(owner, b, 7, 9, tokens[1])])
    require(sorted(results) == ["", owner["owner"]], "stale credential CAS issued multiple grants")
    winner = results.index(owner["owner"])
    verify_tokens(tokens, [a, b][winner], 1)
    loser_ticket = [a, b][1-winner]
    state = db_query("SELECT sign_count::text,backup_state::text FROM genesis.prod_credentials WHERE credential_id="
                     + binary(owner["credential"]))
    require(state == str([8, 9][winner]) + "|true", "counter CAS state mismatch")
    require(db_query("SELECT (used_at IS NULL AND attempt_count=0) FROM genesis.prod_ceremonies WHERE challenge_hash="
                     + binary(loser_ticket["ticket"])) == "t", "stale result consumed losing challenge")
    print("PASS discoverable concurrent distinct tickets same credential: actual owner lock waits, one stale CAS rejected")


def expire_during_token_wait():
    owner, competing = seed_owner(7), seed_owner(0)
    ticket = new_ticket(owner["owner"] + "-expiry", lifetime=12)
    token = digest(owner["owner"] + "-expiry-token")
    conflict = ("INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at) "
        "VALUES(" + binary(token) + ",'" + competing["owner"]
        + "',gen_random_uuid(),clock_timestamp(),clock_timestamp()+interval '1 hour',clock_timestamp());")

    def expire(waiting):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            require(waiting[0].poll() is None, "contender escaped held unique hash")
            if db_query("SELECT expires_at<=clock_timestamp() FROM genesis.prod_ceremonies WHERE challenge_hash="
                        + binary(ticket["ticket"])) == "t":
                return
            time.sleep(0.05)
        raise AssertionError("authentication ticket did not expire while actually blocked")

    require(held_cases(conflict, [complete_sql(owner, ticket, 7, 8, token)], expire, True) == [""],
            "expired blocked authentication returned grant")
    state = db_query("SELECT sign_count::text,backup_state::text,"
        "(SELECT count(*) FROM genesis.auth_sessions WHERE token_hash=" + binary(token) + "),"
        "(SELECT count(*) FROM genesis.prod_session_grants WHERE token_hash=" + binary(token) + "),"
        "(SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash=" + binary(ticket["ticket"])
        + " AND (used_at IS NOT NULL OR attempt_count<>0)) FROM genesis.prod_credentials WHERE credential_id="
        + binary(owner["credential"]))
    require(state == "7|false|0|0|0", "expired blocked result left counter, BS, token, marker or ticket mutations")
    print("PASS discoverable expiry during real token-hash uniqueness wait: exact blocker, atomic counter/BS/token rollback")


def state_changes_during_owner_lock():
    # The verifier first sees an active credential, then another legitimate
    # authority-reducing operation changes account or credential under owner
    # lock. Finalization must observe the committed new state after waiting.
    for resource in ("account", "credential"):
        owner = seed_owner(7)
        ticket = new_ticket(owner["owner"] + "-disable-" + resource)
        token = digest(owner["owner"] + "-disable-token")
        metadata = api_query("SELECT sign_count FROM genesis.prod_authentication_credential("
            + binary(ticket["ticket"]) + "," + binary(ticket["binding"]) + ",1,"
            + binary(owner["credential"]) + "," + binary(owner["handle"]) + ")")
        require(metadata == "7", "pre-change credential metadata was not live")
        if resource == "account":
            hold = "UPDATE genesis.accounts SET state='deleting' WHERE owner_id='" + owner["owner"] + "';"
        else:
            hold = ("SELECT 1 FROM genesis.accounts WHERE owner_id='" + owner["owner"] + "' FOR UPDATE;"
                    "UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id="
                    + binary(owner["credential"]) + ";")
        require(held_cases(hold, [complete_sql(owner, ticket, 7, 8, token)], commit_fixture=True) == [""],
                "authentication grant issued despite committed state change during owner-lock wait")
        state = db_query("SELECT sign_count::text,backup_state::text,"
            "(SELECT count(*) FROM genesis.auth_sessions WHERE token_hash=" + binary(token) + "),"
            "(SELECT count(*) FROM genesis.prod_session_grants WHERE token_hash=" + binary(token) + "),"
            "(SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash=" + binary(ticket["ticket"])
            + " AND (used_at IS NOT NULL OR attempt_count<>0)) FROM genesis.prod_credentials WHERE credential_id="
            + binary(owner["credential"]))
        require(state == "7|false|0|0|0", "committed state-change denial left partial authentication")
        committed = ("SELECT state='deleting' FROM genesis.accounts WHERE owner_id='" + owner["owner"] + "'"
                     if resource == "account" else
                     "SELECT revoked_at IS NOT NULL FROM genesis.prod_credentials WHERE credential_id="
                     + binary(owner["credential"]))
        require(db_query(committed) == "t", "expected authority-reducing state did not commit")
        require(db_query("SELECT expires_at>clock_timestamp() FROM genesis.prod_ceremonies WHERE challenge_hash="
                         + binary(ticket["ticket"])) == "t", "state-change denial confused with expired ticket")
        require(api_query("SELECT sign_count FROM genesis.prod_authentication_credential("
            + binary(ticket["ticket"]) + "," + binary(ticket["binding"]) + ",1,"
            + binary(owner["credential"]) + "," + binary(owner["handle"]) + ")") == "",
                "lookup still accepts disabled state")
    print("PASS discoverable credential/account disabled during observed owner-lock waits: committed state rechecked, no partial grant")


def race_global_quota():
    # Direct synthetic seeding fills to 99, then actual issue functions contend
    # on the precise two-int advisory lock used by migration015.
    db_query("BEGIN;" + GUARD +
        "INSERT INTO genesis.prod_ceremonies(challenge_hash,browser_binding_hash,purpose,policy_version,issued_at,expires_at)"
        " SELECT sha256(convert_to('quota-fixture-'||n,'UTF8')),sha256(convert_to('quota-binding','UTF8')),"
        "'authenticate',1,statement_timestamp(),statement_timestamp()+interval '5 minutes' FROM generate_series(1,"
        "99-(SELECT count(*)::integer FROM genesis.prod_ceremonies WHERE purpose='authenticate' AND used_at IS NULL"
        " AND expires_at>clock_timestamp())) n;COMMIT;")
    values = [{"ticket":digest("quota-race-" + str(n)),"binding":digest("quota-binding")} for n in range(2)]
    result = held_cases("SELECT pg_advisory_xact_lock(1718267891,15);", [issue_sql(v) for v in values])
    require(sorted(result) == ["f", "t"], "global active storage quota raced")
    require(db_query("SELECT count(*) FROM genesis.prod_ceremonies WHERE purpose='authenticate' AND used_at IS NULL AND expires_at>clock_timestamp()")
            == "100", "global quota not exact")
    print("PASS discoverable concurrent global storage quota: observed advisory waits, 99→100 exactly, not distributed rate acceptance")


def run():
    require(db_query("SELECT marker FROM public.genesis_migration_lab_marker") == MARKER, "not a disposable lab")
    race_same_anonymous_ticket()
    race_stale_counter()
    expire_during_token_wait()
    state_changes_during_owner_lock()
    race_global_quota()


if __name__ == "__main__":
    run()
