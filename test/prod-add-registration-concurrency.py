"""Actual guarded isolated additional-credential registration contention."""
from pathlib import Path
import runpy
import subprocess
import time
import uuid

stepup = runpy.run_path(str(Path(__file__).with_name("prod-stepup-concurrency.py")))
support = stepup["support"]
digest, binary = stepup["digest"], stepup["binary"]
db_query, require = stepup["db_query"], stepup["require"]
api_query, held_cases = stepup["api_query"], stepup["held_cases"]
GUARD, MARKER, ARGV = stepup["GUARD"], stepup["MARKER"], support["ARGV"]


def owner_with_proof(lifetime=3600):
    owner = stepup["seed_owner"](0,lifetime)
    db_query("BEGIN;"+GUARD+
        "INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq)"
        " VALUES ('"+owner["owner"]+"',gen_random_uuid(),1,clock_timestamp(),convert_to('synthetic add original','UTF8'),"
        "length('synthetic add original'),1);COMMIT;")
    owner["source"] = digest(owner["owner"]+"-add-source")
    owner["binding"] = digest(owner["owner"]+"-add-binding")
    owner["proof"] = digest(owner["owner"]+"-add-proof")
    require(api_query("SELECT genesis.prod_issue_stepup_challenge("+binary(owner["session"])+","+binary(owner["source"])
        +","+binary(owner["binding"])+",1,'add-credential',NULL)")=="t","add source ticket issue failed")
    require(api_query("SELECT account_id::text FROM genesis.prod_complete_verified_stepup("+binary(owner["session"])+","
        +binary(owner["source"])+","+binary(owner["binding"])+",1,'add-credential',NULL,"
        +binary(owner["second"])+","+binary(owner["handle"])+",0,0,true,false,false,true,"+binary(owner["proof"])+")")
        ==owner["owner"],"add source proof failed")
    return owner


def issue_sql(owner,ticket):
    return ("SELECT account_id::text,encode(user_handle,'hex') FROM genesis.prod_issue_add_registration_challenge("
            +binary(owner["session"])+","+binary(owner["proof"])+","+binary(ticket)+","+binary(owner["binding"])+",1)")


def issue(owner,label):
    ticket=digest(owner["owner"]+label+"-add-ticket")
    require(api_query(issue_sql(owner,ticket))==owner["owner"]+"|"+owner["handle"],"add registration ticket failed")
    return ticket


def complete_sql(owner,ticket,credential):
    return ("SELECT genesis.prod_complete_verified_add_registration("+binary(owner["session"])+","+binary(owner["proof"])+","
        +binary(ticket)+","+binary(owner["binding"])+",1,"+binary(owner["handle"])+","+binary(credential)+
        ",decode('abcd','hex'),-7,0,false,false,true)")


def retained_sql(owner,exclude_session=None,exclude_credential=None):
    quoted="'"+owner["owner"]+"'"
    session_filter=" AND token_hash<>"+binary(exclude_session) if exclude_session else ""
    credential_filter=" AND credential_id<>"+binary(exclude_credential) if exclude_credential else ""
    return ("SELECT sha256(convert_to(jsonb_build_array("
        "(SELECT jsonb_agg(a ORDER BY owner_id) FROM genesis.accounts a WHERE owner_id="+quoted+"),"
        "(SELECT jsonb_agg(s ORDER BY token_hash) FROM genesis.auth_sessions s WHERE owner_id="+quoted+session_filter+"),"
        "(SELECT jsonb_agg(c ORDER BY credential_id) FROM genesis.prod_credentials c WHERE owner_id="+quoted+credential_filter+"),"
        "(SELECT jsonb_agg(p ORDER BY grant_hash) FROM genesis.prod_stepup_grants p WHERE owner_id="+quoted+"),"
        "(SELECT jsonb_agg(t ORDER BY challenge_hash) FROM genesis.prod_ceremonies t WHERE owner_id="+quoted+"),"
        "(SELECT jsonb_agg(i ORDER BY registration_challenge_hash) FROM genesis.prod_add_intents i WHERE owner_id="+quoted+"),"
        "(SELECT jsonb_agg(o ORDER BY session_id) FROM genesis.originals o WHERE owner_id="+quoted+"))::text,'UTF8'))::text")


def preserved(owner):
    quoted="'"+owner["owner"]+"'"
    return db_query("SELECT sha256(convert_to(jsonb_build_array("
        "(SELECT jsonb_agg(a ORDER BY owner_id) FROM genesis.accounts a WHERE owner_id="+quoted+"),"
        "(SELECT jsonb_agg(s ORDER BY token_hash) FROM genesis.auth_sessions s WHERE owner_id="+quoted+"),"
        "(SELECT jsonb_agg(o ORDER BY session_id) FROM genesis.originals o WHERE owner_id="+quoted+"))::text,'UTF8'))::text")


def race_one_proof():
    owner=owner_with_proof()
    tickets=[digest(owner["owner"]+"-ticket-a"),digest(owner["owner"]+"-ticket-b")]
    before=preserved(owner)
    outcomes=held_cases("SELECT 1 FROM genesis.accounts WHERE owner_id='"+owner["owner"]+"' FOR UPDATE;",
        [issue_sql(owner,t) for t in tickets])
    require(sorted(outcomes)==["",owner["owner"]+"|"+owner["handle"]],"same proof assigned multiple tickets")
    winner=tickets[outcomes.index(owner["owner"]+"|"+owner["handle"])]
    loser=tickets[1-tickets.index(winner)]
    require(db_query("SELECT count(*) FROM genesis.prod_add_intents WHERE source_grant_hash="+binary(owner["proof"]))=="1",
            "same proof mapping count incorrect")
    require(db_query("SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash="+binary(loser))=="0",
            "losing issuance left orphan ticket")
    require(db_query("SELECT consumed_at IS NULL FROM genesis.prod_stepup_grants WHERE grant_hash="+binary(owner["proof"]))=="t",
            "ticket issuance consumed proof")
    require(api_query(complete_sql(owner,winner,uuid.uuid4().hex))=="t","winner bound ticket not usable")
    require(preserved(owner)==before,"add changed account/bearer/original")
    print("PASS concurrent same add proof/two registration tickets: actual owner-lock contention, one mapping, no orphan, winner usable")


def race_same_ticket():
    owner=owner_with_proof()
    ticket=issue(owner,"-same")
    credentials=[uuid.uuid4().hex,uuid.uuid4().hex]
    before=preserved(owner)
    outcomes=held_cases("SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash="+binary(ticket)+" FOR UPDATE;",
        [complete_sql(owner,ticket,c) for c in credentials])
    require(sorted(outcomes)==["f","t"],"same registration ticket added multiple credentials")
    state=db_query("SELECT (SELECT count(*) FROM genesis.prod_credentials WHERE credential_id IN("
        +",".join(binary(c) for c in credentials)+")),(SELECT count(*) FROM genesis.prod_stepup_grants WHERE grant_hash="
        +binary(owner["proof"])+" AND consumed_at IS NOT NULL),(SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash="
        +binary(ticket)+" AND used_at IS NOT NULL AND attempt_count=1)")
    require(state=="1|1|1","same ticket race partial or multiple credential/consumption")
    require(preserved(owner)==before,"same-ticket add changed account/bearer/original")
    print("PASS concurrent same add ticket/two credentials: observed lock chain, one new credential and one proof/ticket consume")


def expiry_during_unique_insert():
    competitor=stepup["seed_owner"]()
    owner=owner_with_proof(lifetime=12)
    ticket=issue(owner,"-expiry")
    credential=uuid.uuid4().hex
    before=db_query(retained_sql(owner))
    hold=("INSERT INTO genesis.prod_credentials(owner_id,credential_id,public_key_cose,algorithm,sign_count,backup_eligible,backup_state)"
        " VALUES ('"+competitor["owner"]+"',"+binary(credential)+",decode('cccc','hex'),-7,0,false,false);")
    def expire(waiting):
        deadline=time.monotonic()+15
        while time.monotonic()<deadline:
            require(waiting[0].poll() is None,"add escaped held global credential ID")
            if db_query("SELECT expires_at<=clock_timestamp() FROM genesis.prod_stepup_grants WHERE grant_hash="+binary(owner["proof"]))=="t":
                return
            time.sleep(0.05)
        raise AssertionError("add proof did not expire while actually blocked")
    require(held_cases(hold,[complete_sql(owner,ticket,credential)],expire,True)==["f"],
            "expired blocked add registration returned success")
    require(db_query("SELECT count(*) FROM genesis.prod_credentials WHERE credential_id="+binary(credential))=="0",
            "expired blocked addition left credential")
    require(db_query(retained_sql(owner))==before,"expired add changed credential/proof/ticket/bearer/original/account")
    print("PASS add expiry during real global credential-ID uniqueness wait: exact blocker, full credential/proof/ticket rollback")


def revoked_state_waits():
    for resource in ("session","proof-credential"):
        owner=owner_with_proof()
        ticket=issue(owner,"-revoke-"+resource)
        credential=uuid.uuid4().hex
        before=db_query(retained_sql(owner,owner["session"] if resource=="session" else None,
                                     owner["second"] if resource=="proof-credential" else None))
        if resource=="session":
            hold=("SET LOCAL ROLE genesis_prod_identity_api; SELECT genesis.prod_revoke_session('"
                  +owner["owner"]+"',"+binary(owner["session"])+"); RESET ROLE;")
        else:
            hold=("SELECT 1 FROM genesis.accounts WHERE owner_id='"+owner["owner"]+"' FOR UPDATE;"
                  "UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id="+binary(owner["second"])+";")
        require(held_cases(hold,[complete_sql(owner,ticket,credential)],commit_fixture=True)==["f"],
                "revoked state during owner-lock wait still added")
        committed=("SELECT revoked_at IS NOT NULL FROM genesis.auth_sessions WHERE token_hash="+binary(owner["session"])
                   if resource=="session" else
                   "SELECT revoked_at IS NOT NULL FROM genesis.prod_credentials WHERE credential_id="+binary(owner["second"]))
        require(db_query(committed)=="t","expected authority reduction fixture did not commit")
        require(db_query("SELECT expires_at>clock_timestamp() AND used_at IS NULL AND attempt_count=0 FROM genesis.prod_ceremonies WHERE challenge_hash="
                         +binary(ticket))=="t","revoked-state ticket expired or consumed")
        require(db_query(retained_sql(owner,owner["session"] if resource=="session" else None,
                                      owner["second"] if resource=="proof-credential" else None))==before,
                "revoked-state wait mutated other credential/proof/ticket/original/session")
    print("PASS add current bearer and proof credential revoked during observed owner-lock waits: fresh ticket denied, other state unchanged")


def repeatable_read_denial():
    owner=owner_with_proof()
    ticket=digest(owner["owner"]+"-rr-ticket")
    before=db_query(retained_sql(owner))
    result=subprocess.run(ARGV+["-c","BEGIN ISOLATION LEVEL REPEATABLE READ; SET LOCAL ROLE genesis_prod_identity_api; "
        +issue_sql(owner,ticket)+"; RESET ROLE; "+retained_sql(owner)+"; ROLLBACK;"],capture_output=True,text=True,timeout=10)
    require(result.returncode==0 and result.stdout.strip()==before,"RR add issue accepted or mutated state before rollback")
    require(api_query(issue_sql(owner,ticket))==owner["owner"]+"|"+owner["handle"],"RR-denied live proof not usable under RC")
    credential=uuid.uuid4().hex
    before=db_query(retained_sql(owner))
    result=subprocess.run(ARGV+["-c","BEGIN ISOLATION LEVEL REPEATABLE READ; SET LOCAL ROLE genesis_prod_identity_api; "
        +complete_sql(owner,ticket,credential)+"; RESET ROLE; "+retained_sql(owner)+"; ROLLBACK;"],capture_output=True,text=True,timeout=10)
    require(result.returncode==0 and result.stdout.strip().splitlines()==["f",before],"RR add completion accepted or mutated state before rollback")
    require(api_query(complete_sql(owner,ticket,credential))=="t","RR-denied registration not usable under RC")
    print("PASS add issue/complete fail closed under REPEATABLE READ with unchanged in-transaction state; same live proof/ticket succeed RC")


def run():
    require(db_query("SELECT marker FROM public.genesis_migration_lab_marker")==MARKER,"not disposable lab")
    race_one_proof()
    race_same_ticket()
    expiry_during_unique_insert()
    revoked_state_waits()
    repeatable_read_denial()


if __name__=="__main__":
    run()
