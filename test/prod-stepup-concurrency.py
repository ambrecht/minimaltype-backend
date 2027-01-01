"""Actual guarded isolated step-up evidence contention; no credential mutation
except verified-result counter/BS CAS and no actual cryptographic proof.
"""
from pathlib import Path
import runpy
import time
import uuid

# Reuse the already exercised exact blocker/PID and marker-safe disposable
# PostgreSQL harness, without launching its standalone authentication cases.
support = runpy.run_path(str(Path(__file__).with_name("prod-authentication-concurrency.py")))
digest, binary = support["digest"], support["binary"]
db_query, require = support["db_query"], support["require"]
api_query, held_cases = support["api_query"], support["held_cases"]
GUARD, MARKER = support["GUARD"], support["MARKER"]


def seed_owner(counter=0, lifetime=3600):
    owner = support["seed_owner"](counter)
    owner["second"] = uuid.uuid4().hex
    owner["session"] = digest(owner["owner"] + "-stepup-session")
    db_query("BEGIN;" + GUARD +
        "INSERT INTO genesis.prod_credentials(credential_id,owner_id,public_key_cose,algorithm,"
        "sign_count,backup_eligible,backup_state) VALUES (" + binary(owner["second"])
        + ",'" + owner["owner"] + "',decode('abcd','hex'),-7,0,true,false);"
        "INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at)"
        " VALUES (" + binary(owner["session"]) + ",'" + owner["owner"]
        + "',gen_random_uuid(),statement_timestamp(),statement_timestamp()+interval '"
        + str(lifetime) + " seconds',statement_timestamp());"
        "INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id,authenticated_at)"
        " SELECT token_hash,owner_id," + binary(owner["credential"]) + ",created_at FROM genesis.auth_sessions"
        " WHERE token_hash=" + binary(owner["session"]) + ";COMMIT;")
    return owner


def issue_sql(owner, ticket):
    return ("SELECT genesis.prod_issue_stepup_challenge(" + binary(owner["session"]) + ","
            + binary(ticket["ticket"]) + "," + binary(ticket["binding"]) + ",1,'revoke-all',NULL)")


def issue(owner, label):
    ticket = {"ticket": digest(owner["owner"] + label + "-stepup-ticket"),
              "binding": digest(owner["owner"] + label + "-stepup-binding")}
    require(api_query(issue_sql(owner, ticket)) == "t", "stepup challenge issue failed")
    return ticket


def complete_sql(owner, ticket, credential, previous, new, grant):
    return ("SELECT account_id::text FROM genesis.prod_complete_verified_stepup("
        + binary(owner["session"]) + "," + binary(ticket["ticket"]) + "," + binary(ticket["binding"])
        + ",1,'revoke-all',NULL," + binary(credential) + "," + binary(owner["handle"])
        + "," + str(previous) + "," + str(new) + ",true,false,true,true," + binary(grant) + ")")


def current_snapshot(owner):
    return db_query("SELECT sha256(convert_to(jsonb_agg(s ORDER BY token_hash)::text,'UTF8'))::text "
                    "FROM genesis.auth_sessions s WHERE owner_id='" + owner["owner"] + "'")


def verify_winner(grants, ticket, expected_count=1):
    values = ",".join(binary(g) for g in grants)
    state = db_query("SELECT (SELECT count(*) FROM genesis.prod_stepup_grants WHERE grant_hash IN (" + values + ")),"
        "(SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash=" + binary(ticket["ticket"])
        + " AND used_at IS NOT NULL AND attempt_count=1)")
    require(state == str(expected_count) + "|1", "stepup race left multiple or partial evidence")


def race_one_ticket():
    owner = seed_owner()
    ticket = issue(owner, "-same")
    grants = [digest(owner["owner"] + "-proof-a"), digest(owner["owner"] + "-proof-b")]
    before = current_snapshot(owner)
    results = held_cases("SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash=" + binary(ticket["ticket"]) + " FOR UPDATE;",
        [complete_sql(owner, ticket, owner["credential"], 0, 0, grants[0]),
         complete_sql(owner, ticket, owner["second"], 0, 0, grants[1])])
    require(sorted(results) == ["", owner["owner"]], "same stepup ticket minted multiple grants")
    verify_winner(grants, ticket)
    require(before == current_snapshot(owner), "stepup changed bearer session")
    print("PASS stepup concurrent same ticket/two credentials: observed lock chain, one zero/zero evidence, session unchanged")


def race_stale_cas():
    owner = seed_owner(7)
    a, b = issue(owner, "-a"), issue(owner, "-b")
    grants = [digest(owner["owner"] + "-cas-a"), digest(owner["owner"] + "-cas-b")]
    before = current_snapshot(owner)
    results = held_cases("SELECT 1 FROM genesis.accounts WHERE owner_id='" + owner["owner"] + "' FOR UPDATE;",
        [complete_sql(owner, a, owner["credential"], 7, 8, grants[0]),
         complete_sql(owner, b, owner["credential"], 7, 9, grants[1])])
    require(sorted(results) == ["", owner["owner"]], "stale stepup CAS minted multiple evidence")
    winner = results.index(owner["owner"])
    verify_winner(grants, [a,b][winner])
    require(db_query("SELECT sign_count::text,backup_state::text FROM genesis.prod_credentials WHERE credential_id="
                     + binary(owner["credential"])) == str([8,9][winner]) + "|true", "stepup CAS state mismatch")
    require(db_query("SELECT used_at IS NULL AND attempt_count=0 FROM genesis.prod_ceremonies WHERE challenge_hash="
                     + binary([a,b][1-winner]["ticket"])) == "t", "stale stepup consumed losing ticket")
    require(before == current_snapshot(owner), "stepup CAS changed bearer session")
    print("PASS stepup concurrent separate tickets/same credential: observed owner lock, one stale CAS rejected")


def expiry_during_grant_wait():
    competitor = seed_owner()
    other_ticket = issue(competitor, "-blocker")
    owner = seed_owner(7, lifetime=12)
    ticket = issue(owner, "-expires")
    grant = digest(owner["owner"] + "-expiry-grant")
    before = current_snapshot(owner)
    hold = ("INSERT INTO genesis.prod_stepup_grants(grant_hash,challenge_hash,owner_id,session_token_hash,"
        "verified_credential_id,issued_at,expires_at) VALUES (" + binary(grant) + ","
        + binary(other_ticket["ticket"]) + ",'" + competitor["owner"] + "'," + binary(competitor["session"])
        + "," + binary(competitor["credential"]) + ",statement_timestamp(),statement_timestamp()+interval '1 minute');")

    def expire(waiting):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            require(waiting[0].poll() is None, "stepup escaped held grant hash")
            if db_query("SELECT expires_at<=clock_timestamp() FROM genesis.prod_ceremonies WHERE challenge_hash="
                        + binary(ticket["ticket"])) == "t":
                require(db_query("SELECT expires_at<=clock_timestamp() FROM genesis.auth_sessions WHERE token_hash="
                                 + binary(owner["session"])) == "t", "ticket did not reflect session deadline")
                return
            time.sleep(0.05)
        raise AssertionError("current session/ticket did not expire while actually blocked")

    require(held_cases(hold,[complete_sql(owner,ticket,owner["credential"],7,8,grant)],expire,True) == [""],
            "expired blocked stepup returned evidence")
    state = db_query("SELECT sign_count::text,backup_state::text,"
        "(SELECT count(*) FROM genesis.prod_stepup_grants WHERE grant_hash=" + binary(grant) + "),"
        "(SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash=" + binary(ticket["ticket"])
        + " AND (used_at IS NOT NULL OR attempt_count<>0)) FROM genesis.prod_credentials WHERE credential_id="
        + binary(owner["credential"]))
    require(state == "7|false|0|0", "expired blocked grant left partial state")
    require(before == current_snapshot(owner), "expired stepup changed bearer session")
    print("PASS stepup expiry during real grant-hash uniqueness wait: exact blocker, session deadline, counter/BS/evidence rollback")


def revoked_current_wait():
    owner = seed_owner(7)
    ticket = issue(owner,"-revoke")
    grant = digest(owner["owner"]+"-revocation-grant")
    # Admin fixture performs the same owner-locked authority reduction; commit
    # while the verifier's completion actually waits on that account lock.
    hold = "SELECT 1 FROM genesis.accounts WHERE owner_id='" + owner["owner"] + "' FOR UPDATE;"
    hold += "UPDATE genesis.auth_sessions SET revoked_at=clock_timestamp() WHERE token_hash=" + binary(owner["session"]) + ";"
    require(held_cases(hold,[complete_sql(owner,ticket,owner["second"],0,0,grant)],commit_fixture=True)==[""],
            "revoked current session minted stepup grant")
    require(db_query("SELECT revoked_at IS NOT NULL FROM genesis.auth_sessions WHERE token_hash="
                     + binary(owner["session"]))=="t","fixture revocation did not commit")
    require(db_query("SELECT expires_at>clock_timestamp() AND used_at IS NULL AND attempt_count=0 FROM genesis.prod_ceremonies WHERE challenge_hash="
                     + binary(ticket["ticket"]))=="t","revocation test donor expired or consumed")
    require(db_query("SELECT count(*) FROM genesis.prod_stepup_grants WHERE grant_hash="+binary(grant))=="0",
            "revoked current session left evidence")
    require(db_query("SELECT sign_count::text,backup_state::text FROM genesis.prod_credentials WHERE credential_id="
                     + binary(owner["second"]))=="0|false","revoked current session mutated independent proof credential")
    print("PASS current production session revoked during actual owner-lock wait: fresh ticket denied, no evidence or proof state mutation")


def run():
    require(db_query("SELECT marker FROM public.genesis_migration_lab_marker")==MARKER,"not disposable lab")
    race_one_ticket()
    race_stale_cas()
    expiry_during_grant_wait()
    revoked_current_wait()


if __name__=="__main__":
    run()
