"""Actual guarded isolated lifecycle authority-reduction contention.
Only disposable synthetic credentials, sessions and already-issued SQL proofs.
"""
from pathlib import Path
import runpy
import subprocess
import time

stepup = runpy.run_path(str(Path(__file__).with_name("prod-stepup-concurrency.py")))
support = stepup["support"]
digest, binary = stepup["digest"], stepup["binary"]
db_query, require = stepup["db_query"], stepup["require"]
api_query, held_cases = stepup["api_query"], stepup["held_cases"]
GUARD, MARKER, ARGV = stepup["GUARD"], stepup["MARKER"], support["ARGV"]


def seed_owner(lifetime=3600):
    owner = stepup["seed_owner"](0, lifetime)
    owner["second_session"] = digest(owner["owner"] + "-lifecycle-second-session")
    db_query("BEGIN;" + GUARD +
        "INSERT INTO genesis.auth_sessions(token_hash,owner_id,family_id,created_at,expires_at,last_seen_at) VALUES("
        + binary(owner["second_session"]) + ",'" + owner["owner"]
        + "',gen_random_uuid(),statement_timestamp(),statement_timestamp()+interval '1 hour',statement_timestamp());"
        "INSERT INTO genesis.prod_session_grants(token_hash,owner_id,credential_id,authenticated_at)"
        " SELECT token_hash,owner_id," + binary(owner["second"]) + ",created_at FROM genesis.auth_sessions"
        " WHERE token_hash=" + binary(owner["second_session"]) + ";"
        "INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq)"
        " VALUES ('" + owner["owner"] + "',gen_random_uuid(),1,clock_timestamp(),convert_to('synthetic lifecycle original','UTF8'),"
        "length('synthetic lifecycle original'),1);COMMIT;")
    return owner


def proof(owner, bearer, target, verifier, label):
    action = "revoke-all" if target is None else "remove-credential"
    action_sql = "'" + action + "'," + ("NULL" if target is None else binary(target))
    fixture = {"ticket": digest(owner["owner"] + label + "-lifecycle-ticket"),
               "binding": digest(owner["owner"] + label + "-lifecycle-binding"),
               "proof": digest(owner["owner"] + label + "-lifecycle-proof"),
               "bearer": bearer, "target": target}
    require(api_query("SELECT genesis.prod_issue_stepup_challenge(" + binary(bearer) + "," + binary(fixture["ticket"])
        + "," + binary(fixture["binding"]) + ",1," + action_sql + ")") == "t", "lifecycle donor ticket issue failed")
    require(api_query("SELECT account_id::text FROM genesis.prod_complete_verified_stepup("
        + binary(bearer) + "," + binary(fixture["ticket"]) + "," + binary(fixture["binding"]) + ",1," + action_sql + ","
        + binary(verifier) + "," + binary(owner["handle"]) + ",0,0,true,false,false,true," + binary(fixture["proof"]) + ")")
        == owner["owner"],"lifecycle donor verified-result evidence failed")
    return fixture


def apply_sql(fixture):
    args = ",".join(binary(fixture[key]) for key in ("bearer","proof","binding"))
    if fixture["target"] is not None:
        return "SELECT revoked_sessions FROM genesis.prod_remove_credential(" + args + "," + binary(fixture["target"]) + ")"
    return "SELECT revoked_sessions FROM genesis.prod_revoke_all_sessions(" + args + ")"


def fingerprint_sql(owner, exclude_token=None):
    quoted = "'" + owner["owner"] + "'"
    token_filter = " AND token_hash<>" + binary(exclude_token) if exclude_token else ""
    return ("SELECT sha256(convert_to(jsonb_build_array("
        "(SELECT jsonb_agg(c ORDER BY credential_id) FROM genesis.prod_credentials c WHERE owner_id=" + quoted + "),"
        "(SELECT jsonb_agg(s ORDER BY token_hash) FROM genesis.auth_sessions s WHERE owner_id=" + quoted + token_filter + "),"
        "(SELECT jsonb_agg(p ORDER BY grant_hash) FROM genesis.prod_stepup_grants p WHERE owner_id=" + quoted + "),"
        "(SELECT jsonb_agg(o ORDER BY session_id) FROM genesis.originals o WHERE owner_id=" + quoted + "))::text,'UTF8'))::text")


def fingerprint(owner, exclude_token=None):
    return db_query(fingerprint_sql(owner, exclude_token))


def original(owner):
    return db_query("SELECT sha256(convert_to(jsonb_agg(o ORDER BY session_id)::text,'UTF8'))::text FROM genesis.originals o WHERE owner_id='"
                    + owner["owner"] + "'")


def last_two_removals():
    owner = seed_owner()
    a = proof(owner,owner["session"],owner["credential"],owner["credential"],"-last-a")
    b = proof(owner,owner["second_session"],owner["second"],owner["second"],"-last-b")
    retained = original(owner)
    results = held_cases("SELECT 1 FROM genesis.accounts WHERE owner_id='" + owner["owner"] + "' FOR UPDATE;",
                         [apply_sql(a),apply_sql(b)])
    require(sorted(results)==["","1"],"concurrent last two removals did not permit exactly one")
    winner = [a,b][results.index("1")]
    loser = [a,b][1-results.index("1")]
    require(db_query("SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='" + owner["owner"] + "' AND revoked_at IS NULL")=="1",
            "concurrent removal lost last active key")
    require(db_query("SELECT revoked_at IS NOT NULL FROM genesis.prod_credentials WHERE credential_id="+binary(winner["target"]))=="t",
            "winner target not revoked")
    require(db_query("SELECT revoked_at IS NULL FROM genesis.prod_credentials WHERE credential_id="+binary(loser["target"]))=="t",
            "loser target was revoked")
    require(api_query("SELECT account_id::text FROM genesis.prod_authenticate_session("+binary(loser["bearer"])+")")==owner["owner"],
            "loser current bearer not live; actual last-key guard not demonstrated")
    require(db_query("SELECT consumed_at IS NULL AND expires_at>clock_timestamp() FROM genesis.prod_stepup_grants WHERE grant_hash="
        +binary(loser["proof"]))=="t","losing proof consumed/expired; actual last-key guard not demonstrated")
    require(db_query("SELECT consumed_at IS NOT NULL FROM genesis.prod_stepup_grants WHERE grant_hash="+binary(winner["proof"]))=="t",
            "winner proof not consumed")
    require(original(owner)==retained,"concurrent removal changed original")
    print("PASS concurrent last-two credential removals: observed owner-lock contention, one active key and live losing bearer/proof preserved")


def expiry_during_write(action):
    owner = seed_owner(lifetime=12)
    target = owner["second"] if action=="remove" else None
    fixture = proof(owner,owner["session"],target,owner["credential"],"-expiry-"+action)
    before = fingerprint(owner)
    # Guarded admin fixture holds a noncurrent token row without owner lock
    # so the reduction's bulk UPDATE must actually wait after authorization.
    hold = "SELECT 1 FROM genesis.auth_sessions WHERE token_hash="+binary(owner["second_session"])+" FOR UPDATE;"
    def expire(waiting):
        deadline = time.monotonic()+15
        while time.monotonic()<deadline:
            require(waiting[0].poll() is None,"authority reduction escaped held token row")
            if db_query("SELECT expires_at<=clock_timestamp() FROM genesis.prod_stepup_grants WHERE grant_hash="+binary(fixture["proof"]))=="t":
                return
            time.sleep(0.05)
        raise AssertionError("lifecycle proof did not expire while actually blocked")
    require(held_cases(hold,[apply_sql(fixture)],expire,True)==[""],"expired authority reduction still returned success")
    require(fingerprint(owner)==before,"expired authority reduction left credential/session/proof/original mutation")
    require(db_query("SELECT consumed_at IS NULL FROM genesis.prod_stepup_grants WHERE grant_hash="+binary(fixture["proof"]))=="t",
            "expired operation consumed proof")
    print("PASS "+action+" expiry during actual noncurrent session-row wait: exact blocker, full credential/session/proof/original rollback")


def current_revocation_waits():
    # Normal owner-first API revocation, then a distinct guarded privileged
    # fixture bypassing owner lock solely to force the current token row lock.
    # The latter is defense in depth, not a legal runtime revocation path.
    for mode in ("owner", "row"):
        owner = seed_owner()
        fixture = proof(owner,owner["session"],owner["second"],owner["credential"],"-current-revoke-"+mode)
        before = fingerprint(owner,owner["session"])
        if mode == "owner":
            hold = ("SET LOCAL ROLE genesis_prod_identity_api; SELECT genesis.prod_revoke_session('"
                    + owner["owner"] + "'," + binary(owner["session"]) + "); RESET ROLE;")
        else:
            hold = "UPDATE genesis.auth_sessions SET revoked_at=clock_timestamp() WHERE token_hash="+binary(owner["session"])+";"
        require(held_cases(hold,[apply_sql(fixture)],commit_fixture=True)==[""],
                "current bearer revocation wait allowed authority reduction")
        require(db_query("SELECT revoked_at IS NOT NULL FROM genesis.auth_sessions WHERE token_hash="+binary(owner["session"]))=="t",
                "expected current bearer revocation did not commit")
        require(db_query("SELECT consumed_at IS NULL AND expires_at>clock_timestamp() FROM genesis.prod_stepup_grants WHERE grant_hash="
                         +binary(fixture["proof"]))=="t","current revoke refusal consumed or used expired proof")
        require(fingerprint(owner,owner["session"])==before,"current revoke refusal mutated other token/key/proof/original")
    print("PASS current bearer revoked during owner-first and guarded admin token-row waits: proof fresh/unconsumed, other state unchanged")


def repeatable_read_denial():
    owner = seed_owner()
    a = proof(owner,owner["session"],owner["second"],owner["credential"],"-rr-remove")
    before = fingerprint(owner)
    result = subprocess.run(ARGV+["-c","BEGIN ISOLATION LEVEL REPEATABLE READ; SET LOCAL ROLE genesis_prod_identity_api; "
        +apply_sql(a)+"; RESET ROLE; "+fingerprint_sql(owner)+"; ROLLBACK;"],capture_output=True,text=True,timeout=10)
    require(result.returncode==0 and result.stdout.strip()==before,"RR removal accepted or mutated state before rollback")
    require(fingerprint(owner)==before,"RR removal left mutation")
    require(api_query(apply_sql(a))=="1","valid RR-denied proof not usable under RC")
    b = proof(owner,owner["session"],None,owner["credential"],"-rr-all")
    before = fingerprint(owner)
    result = subprocess.run(ARGV+["-c","BEGIN ISOLATION LEVEL REPEATABLE READ; SET LOCAL ROLE genesis_prod_identity_api; "
        +apply_sql(b)+"; RESET ROLE; "+fingerprint_sql(owner)+"; ROLLBACK;"],capture_output=True,text=True,timeout=10)
    require(result.returncode==0 and result.stdout.strip()==before,"RR revoke-all accepted or mutated state before rollback")
    require(fingerprint(owner)==before,"RR revoke-all left mutation")
    require(api_query(apply_sql(b))=="1","valid RR-denied revoke-all proof not usable under RC")
    print("PASS remove and revoke-all fail closed under REPEATABLE READ, in-transaction exact state unchanged, same live proofs succeed under READ COMMITTED")


def run():
    require(db_query("SELECT marker FROM public.genesis_migration_lab_marker")==MARKER,"not disposable lab")
    last_two_removals()
    expiry_during_write("remove")
    expiry_during_write("revoke-all")
    current_revocation_waits()
    repeatable_read_denial()


if __name__ == "__main__":
    run()
