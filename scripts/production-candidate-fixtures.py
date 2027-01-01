"""Private test-only descriptor/provision/evidence helper.

No network, no production data/config. Raw synthetic grants/passwords/key
never printed except private SQL stdin where the role password and handle
are needed; onboarding grant only its digest enters SQL.
"""
import base64
import hashlib
import json
import os
import pathlib
import re
import secrets
import stat
import sys

MARKER = "MINIMALTYPE_PRODUCTION_STAGE_ONLY"
OWNERS = ["00000000-0000-4000-8000-000000003001", "00000000-0000-4000-8000-000000003002"]


def require(condition):
    if not condition:
        raise RuntimeError("invalid isolated verifier fixture/evidence")


def private_read(root, name, maximum=8192):
    path = root / name
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as file:
        info = os.fstat(file.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and stat.S_IMODE(info.st_mode) == 0o600 and info.st_size <= maximum)
        return file.read(maximum + 1)


def private_create(root, name, data):
    fd = os.open(root / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as file:
        file.write(data)


def text(root, name):
    return private_read(root, name).decode().rstrip("\n")


def b64(raw):
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def decode(value):
    return base64.urlsafe_b64decode(value + "=" * ((4 - len(value) % 4) % 4))


def generate(root):
    for name in ("admin.password", "prod_entry.password", "prod_bearer.password", "prod_app.password", "prod_search.password", "prod_entry.key", "prod_archive.key", "prod_cursor.key", "prod_rate.key", "nonce"):
        private_create(root, name, (secrets.token_hex(32) + "\n").encode())
    fixtures = [{"ownerId": owner, "userHandle": b64(secrets.token_bytes(32)), "onboardingGrant": b64(secrets.token_bytes(48))} for owner in OWNERS]
    private_create(root, "fixtures.json", json.dumps(fixtures).encode())
    private_create(root, "report.json", b"")


def fixture_sql(root, search_test=False, live_test=False, billing_test=False):
    nonce, entry_password, bearer_password = (text(root, name) for name in ("nonce", "prod_entry.password", "prod_bearer.password"))
    require(all(re.fullmatch(r"[a-f0-9]{64}", item) for item in (nonce, entry_password, bearer_password)))
    app_password = text(root, "prod_app.password")
    search_password = text(root, "prod_search.password")
    require(re.fullmatch(r"[a-f0-9]{64}", app_password) and re.fullmatch(r"[a-f0-9]{64}", search_password))
    fixtures = json.loads(private_read(root, "fixtures.json"))
    require([obj["ownerId"] for obj in fixtures] == OWNERS)
    sql = f"""BEGIN;
CREATE TABLE public.prod_stage_marker(marker text PRIMARY KEY,nonce text NOT NULL);
INSERT INTO public.prod_stage_marker VALUES('{MARKER}','{nonce}');
REVOKE ALL ON public.prod_stage_marker FROM PUBLIC;
CREATE ROLE prod_stage_entry LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '{entry_password}';
CREATE ROLE prod_stage_bearer LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '{bearer_password}';
GRANT genesis_prod_entry_api,genesis_prod_lifecycle_api TO prod_stage_entry WITH INHERIT TRUE,SET FALSE;
GRANT genesis_prod_bearer_api TO prod_stage_bearer WITH INHERIT TRUE,SET FALSE;
CREATE ROLE prod_stage_app LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '{app_password}';
GRANT genesis_app,genesis_prod_context_api TO prod_stage_app WITH INHERIT TRUE,SET FALSE;
CREATE ROLE prod_stage_search LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '{search_password}';
GRANT genesis_prod_search_worker TO prod_stage_search WITH INHERIT TRUE,SET FALSE;
GRANT SELECT ON public.prod_stage_marker TO prod_stage_entry,prod_stage_bearer,prod_stage_app,prod_stage_search;
"""
    for fixture in fixtures:
        owner = fixture["ownerId"]
        handle = decode(fixture["userHandle"])
        grant = fixture["onboardingGrant"]
        require(len(handle) == 32 and re.fullmatch(r"[A-Za-z0-9_-]{64}", grant))
        digest = hashlib.sha256(grant.encode()).hexdigest()
        sql += f"""INSERT INTO genesis.accounts(owner_id) VALUES('{owner}');
INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until) VALUES('{owner}','cloud_sync',statement_timestamp()+interval '1 day');
INSERT INTO genesis.prod_user_handles(owner_id,user_handle) VALUES('{owner}',decode('{handle.hex()}','hex'));
INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at)
VALUES('{owner}',decode('{digest}','hex'),statement_timestamp(),statement_timestamp()+interval '15 minutes');
"""
    if search_test:
        # Guarded synthetic only. A real retry and a seeded fifth-failure
        # exercise durable job recovery without changing original bytes.
        sql += """CREATE FUNCTION public.lab_search_seed_failure() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,genesis,pg_temp AS $$ BEGIN
 IF NEW.session_id='00000000-0000-4000-8000-000000000002' THEN NEW.attempts:=4; END IF;
 RETURN NEW;
END $$;
CREATE FUNCTION public.lab_search_fail_chunk() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,genesis,pg_temp AS $$ BEGIN
 IF EXISTS(SELECT 1 FROM genesis.search_jobs j WHERE j.owner_id=NEW.owner_id AND j.session_id=NEW.session_id
 AND ((NEW.session_id='00000000-0000-4000-8000-000000000001' AND j.attempts=0)
 OR (NEW.session_id='00000000-0000-4000-8000-000000000002' AND j.attempts=4)))
 THEN RAISE EXCEPTION 'synthetic projection fault'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER lab_search_seed BEFORE INSERT ON genesis.search_jobs FOR EACH ROW EXECUTE FUNCTION public.lab_search_seed_failure();
CREATE TRIGGER lab_search_fail BEFORE INSERT ON genesis.search_chunks FOR EACH ROW EXECUTE FUNCTION public.lab_search_fail_chunk();
"""
    if live_test:
        # Private synthetic entitlement and short expiry fault only. The
        # actual stage default never provisions publication permissions.
        sql += f"""INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until)
VALUES('{OWNERS[0]}','live_publish',clock_timestamp()+interval '1 day'),
      ('{OWNERS[1]}','live_publish',clock_timestamp()+interval '1 day');
CREATE FUNCTION public.lab_live_expiry() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,genesis,pg_temp AS $$ BEGIN
 IF (SELECT marker FROM public.prod_stage_marker)<>'{MARKER}' THEN RAISE EXCEPTION 'not fixture'; END IF;
 IF NEW.owner_id='{OWNERS[0]}' AND NEW.broadcast_id='00000000-0000-4000-8000-000000009002'
 THEN NEW.expires_at:=NEW.created_at+interval '2 seconds'; END IF;
 IF NEW.owner_id='{OWNERS[1]}' AND NEW.broadcast_id='00000000-0000-4000-8000-000000009001'
 THEN UPDATE genesis.entitlements SET valid_until=clock_timestamp()+interval '5 seconds'
      WHERE owner_id=NEW.owner_id AND entitlement='live_publish'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.lab_live_expiry() FROM PUBLIC;
CREATE TRIGGER lab_live_expiry BEFORE INSERT ON genesis.prod_live_broadcasts FOR EACH ROW EXECUTE FUNCTION public.lab_live_expiry();
"""
    if billing_test:
        # Only the trusted disposable fixture provisions a mapping and
        # binds it to the *exact existing synthetic* cloud entitlement.
        for name in ("mock_billing.password","mock_billing.key"):
            private_create(root,name,(secrets.token_hex(32)+"\n").encode())
        customers=[{"ownerId":owner,"customerId":secrets.token_hex(32)} for owner in OWNERS]
        private_create(root,"mock_billing.json",json.dumps(customers,separators=(",",":")).encode())
        password=text(root,"mock_billing.password")
        sql += f"""CREATE ROLE prod_stage_mock_billing LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '{password}';
GRANT genesis_prod_mock_billing_api TO prod_stage_mock_billing WITH INHERIT TRUE,SET FALSE;
GRANT SELECT ON public.prod_stage_marker TO prod_stage_mock_billing;
"""
        for customer in customers:
            sql += f"""INSERT INTO genesis.prod_mock_billing_customers(customer_ref,owner_id,expected_valid_until)
SELECT decode('{customer["customerId"]}','hex'),owner_id,valid_until FROM genesis.entitlements
WHERE owner_id='{customer["ownerId"]}' AND entitlement='cloud_sync';
"""
    sql += "COMMIT;\n"
    # Private file and redirected SQL stdin, not human logs.
    private_create(root, "fixture.sql", sql.encode())


def descriptor(root, commit, schema_sha, schema_path):
    require(re.fullmatch(r"[a-f0-9]{40}", commit) and re.fullmatch(r"[a-f0-9]{64}", schema_sha))
    schema = pathlib.Path(schema_path).resolve()
    require(schema.is_file() and hashlib.sha256(schema.read_bytes()).hexdigest() == schema_sha)
    port = int(text(root, "http-port"))
    require(1024 <= port <= 65535)
    fixture = {
        "kind": "synthetic-production-candidate-v1",
        "backendCommit": commit,
        "contractSha256": schema_sha,
        "contractPath": str(schema),
        "entryUrl": f"http://127.0.0.1:{port}",
        "entryHost": "minimaltype-prod-entry.invalid",
        "entryKeyId": "stage-entry",
        "entryKey": text(root, "prod_entry.key"),
        "archiveUrl": f"http://127.0.0.1:{int(text(root, 'archive-port'))}",
        "archiveHost": "minimaltype-prod-archive.invalid",
        "archiveKeyId": "stage-archive",
        "archiveKey": text(root, "prod_archive.key"),
        "syntheticBrowserRpId": "localhost",
        "fixtures": json.loads(private_read(root, "fixtures.json")),
    }
    if (root/"mock_billing.json").is_file():
        port=int(text(root,"mock-billing-port"))
        require(1024<=port<=65535)
        fixture["mockBilling"]={"url":f"http://127.0.0.1:{port}","host":"minimaltype-mock-billing.invalid",
            "key":text(root,"mock_billing.key"),"customers":json.loads(private_read(root,"mock_billing.json"))}
    private_create(root, "descriptor.json", json.dumps(fixture, separators=(",", ":")).encode())


def report_sql(root):
    report = json.loads(private_read(root, "report.json"))
    preverify_virtual = report.get("kind") == "production-candidate-session-preverify-virtual"
    expected_fields={"kind","registeredOwners","committedGrants","positiveChecks","negativeChecks","bearers","revokedBearers","originals"}
    require(set(report) == (expected_fields | {"preverifyEvidence"} if preverify_virtual else expected_fields))
    if preverify_virtual:
        proof=report["preverifyEvidence"]
        require(isinstance(proof,dict) and set(proof)=={"minuteBucket","failedChallengeSha256"})
        require(type(proof["minuteBucket"]) is int and 0<proof["minuteBucket"]<1000000000)
        require(isinstance(proof["failedChallengeSha256"],str) and re.fullmatch(r"[a-f0-9]{64}",proof["failedChallengeSha256"]))
    require(report["kind"] in ("production-transport-smoke", "production-mock-billing-smoke", "production-rate-smoke", "production-preverify-smoke", "production-closure-smoke", "production-closure-preverify-smoke", "production-search-closure-preverify-smoke", "production-live-search-closure-preverify-smoke", "production-session-management-smoke", "production-candidate-session-management-virtual", "production-candidate-session-preverify-virtual", "production-lifecycle-smoke", "production-candidate-lifecycle-virtual", "production-candidate-virtual", "production-webauthn-virtual", "webauthn-virtual"))
    for name in ("registeredOwners", "committedGrants", "positiveChecks", "negativeChecks"):
        require(type(report[name]) is int and 0 <= report[name] <= 10000)
    require(report["registeredOwners"] == 2 and 4 <= report["committedGrants"] <= 50)
    if report["kind"] in ("production-transport-smoke","production-mock-billing-smoke"):
        require(report["committedGrants"] == 4)
    require(report["positiveChecks"] > 0 and report["negativeChecks"] > 0 and isinstance(report["bearers"], list))
    require(len(report["bearers"]) == report["committedGrants"])
    evidence = []
    for row in report["bearers"]:
        require(isinstance(row, dict) and set(row) == {"ownerId", "sha256"})
        require(row["ownerId"] in OWNERS and isinstance(row["sha256"], str) and re.fullmatch(r"[a-f0-9]{64}", row["sha256"]))
        evidence.append((row["ownerId"], row["sha256"]))
    registered = {owner for owner, _ in evidence}
    require(registered == set(OWNERS) and len({digest for _, digest in evidence}) == len(evidence))
    owner_counts = {owner: sum(1 for observed, _ in evidence if observed == owner) for owner in OWNERS}
    require(all(count >= 2 for count in owner_counts.values()))
    if report["kind"] in ("production-transport-smoke","production-mock-billing-smoke"):
        require(all(count == 2 for count in owner_counts.values()))
    revoked = report["revokedBearers"]
    require(isinstance(revoked, list) and len(set(revoked)) == len(revoked) and set(revoked) <= {digest for _,digest in evidence} and len(revoked) > 0)
    originals = report["originals"]
    require(isinstance(originals, list) and 2 <= len(originals) <= 100 and {row["ownerId"] for row in originals} == set(OWNERS))
    uid = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
    for row in originals:
        require(set(row) == {"ownerId","sessionId","operationId","textSha256"} and row["ownerId"] in OWNERS and uid.fullmatch(row["sessionId"]) and uid.fullmatch(row["operationId"]) and re.fullmatch(r"[a-f0-9]{64}",row["textSha256"]))
    require(len({(r["ownerId"],r["sessionId"]) for r in originals}) == len(originals) and len({(r["ownerId"],r["operationId"]) for r in originals}) == len(originals))
    values = ",".join(f"('{owner}'::uuid,decode('{digest}','hex'))" for owner,digest in evidence)
    fixtures = json.loads(private_read(root, "fixtures.json"))
    owner_list = ",".join("'" + owner + "'::uuid" for owner in OWNERS)
    billing_management = report["kind"] == "production-mock-billing-smoke"
    live_management = report["kind"] == "production-live-search-closure-preverify-smoke"
    search_management = live_management or report["kind"] == "production-search-closure-preverify-smoke"
    closure_management = search_management or report["kind"] in ("production-closure-smoke","production-closure-preverify-smoke")
    preverify_management = search_management or report["kind"] in ("production-preverify-smoke","production-closure-preverify-smoke")
    rate_management = preverify_management or report["kind"] == "production-rate-smoke"
    session_management = closure_management or rate_management or preverify_virtual or report["kind"] in ("production-session-management-smoke", "production-candidate-session-management-virtual")
    lifecycle = session_management or report["kind"] in ("production-lifecycle-smoke", "production-candidate-lifecycle-virtual")
    expected = report["registeredOwners"]
    credential_total = 3 if lifecycle else expected
    stepup_success = 8 if closure_management else 5 if session_management else 4 if lifecycle else 0
    stepup_consumed = 6 if closure_management else stepup_success-1
    add_success = 1 if lifecycle else 0
    count = report["committedGrants"]
    admin = f"""DO $$ BEGIN
IF (SELECT count(*) FROM genesis.accounts)<>2 OR EXISTS(SELECT 1 FROM genesis.accounts WHERE owner_id NOT IN ({owner_list}))
   OR (SELECT count(*) FROM genesis.prod_user_handles)<>2
   OR (SELECT count(*) FROM genesis.prod_credentials)<>{credential_total}
   OR (SELECT count(DISTINCT owner_id) FROM genesis.prod_credentials)<>{expected}
   OR (SELECT count(DISTINCT credential_id) FROM genesis.prod_credentials)<>{credential_total}
   OR (SELECT count(*) FROM genesis.prod_onboarding_grants)<>2
   OR (SELECT count(*) FROM genesis.auth_sessions)<>{count}
   OR (SELECT count(*) FROM genesis.prod_session_grants)<>{count}
   OR EXISTS(SELECT 1 FROM genesis.alpha_session_grants)
   OR (SELECT count(*) FROM genesis.originals)<>{len(originals)}
   OR (SELECT count(*) FROM genesis.session_state)<>{len(originals)}
   OR (SELECT count(*) FROM genesis.operation_receipts)<>{len(originals)}
   OR (SELECT count(*) FROM genesis.changes)<>{len(originals)}
   OR EXISTS(SELECT * FROM (VALUES {values}) expected(owner_id,token_hash)
            EXCEPT SELECT owner_id,token_hash FROM genesis.prod_session_grants)
   OR EXISTS(SELECT owner_id,token_hash FROM genesis.auth_sessions
            EXCEPT SELECT * FROM (VALUES {values}) expected(owner_id,token_hash))
   OR (SELECT count(*) FROM genesis.prod_ceremonies WHERE purpose='register-onboard' AND used_at IS NOT NULL AND attempt_count=1)<>{expected}
   OR (SELECT count(*) FROM genesis.prod_ceremonies WHERE purpose='authenticate' AND used_at IS NOT NULL AND attempt_count=1)<>{count-expected}
   OR (SELECT count(*) FROM genesis.prod_ceremonies WHERE used_at IS NOT NULL)<>{count+stepup_success+add_success}
THEN RAISE EXCEPTION 'synthetic verifier committed-state mismatch'; END IF;
"""
    for row in fixtures:
        owner = row["ownerId"]
        expected_credentials = 2 if lifecycle and owner==OWNERS[0] else 1
        handle_hex = decode(row["userHandle"]).hex()
        digest = hashlib.sha256(row["onboardingGrant"].encode()).hexdigest()
        consumed = "true" if owner in registered else "false"
        admin += f"""IF NOT EXISTS(SELECT 1 FROM genesis.prod_user_handles WHERE owner_id='{owner}' AND user_handle=decode('{handle_hex}','hex'))
  OR NOT EXISTS(SELECT 1 FROM genesis.prod_onboarding_grants WHERE owner_id='{owner}' AND grant_hash=decode('{digest}','hex') AND (consumed_at IS NOT NULL)={consumed})
THEN RAISE EXCEPTION 'synthetic verifier fixture binding mismatch'; END IF;
IF (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='{owner}')<>{expected_credentials}
   OR (SELECT count(*) FROM genesis.auth_sessions WHERE owner_id='{owner}')<>{owner_counts[owner]}
   OR (SELECT count(*) FROM genesis.prod_session_grants g JOIN genesis.prod_credentials c USING(owner_id,credential_id)
       WHERE g.owner_id='{owner}')<>{owner_counts[owner]}
   OR (SELECT count(*) FROM genesis.prod_ceremonies WHERE owner_id='{owner}' AND purpose='register-onboard' AND used_at IS NOT NULL AND attempt_count=1)<>1
THEN RAISE EXCEPTION 'synthetic verifier per-owner committed-state mismatch'; END IF;
"""
    if lifecycle:
        require(count==(6 if session_management else 5) and len(revoked)==(5 if session_management else 4) and owner_counts[OWNERS[0]]==(4 if session_management else 3) and owner_counts[OWNERS[1]]==2)
        admin += f"""IF (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='{OWNERS[0]}' AND revoked_at IS NOT NULL)<>1
        OR (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='{OWNERS[0]}' AND revoked_at IS NULL)<>1
        OR (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id='{OWNERS[1]}' AND revoked_at IS NULL)<>1
        OR (SELECT count(*) FROM genesis.prod_stepup_grants)<>{stepup_success}
        OR (SELECT count(*) FROM genesis.prod_stepup_grants WHERE consumed_at IS NOT NULL)<>{stepup_consumed}
        OR (SELECT count(*) FROM genesis.prod_add_intents)<>1
        THEN RAISE EXCEPTION 'synthetic lifecycle proof, credential and consumption mismatch'; END IF;
"""
    if session_management:
        admin += """IF (SELECT count(*) FROM genesis.prod_session_grants WHERE octet_length(session_ref)=16)<>6
 OR (SELECT count(DISTINCT session_ref) FROM genesis.prod_session_grants)<>6
 OR (SELECT count(*) FROM genesis.prod_stepup_intents i
 JOIN genesis.prod_stepup_grants g ON g.challenge_hash=i.challenge_hash
 JOIN genesis.prod_session_grants m ON m.owner_id=i.owner_id AND m.session_ref=i.target_session_ref
 JOIN genesis.auth_sessions a ON a.owner_id=m.owner_id AND a.token_hash=m.token_hash
 WHERE i.action='revoke-session' AND g.consumed_at IS NOT NULL
 AND m.token_hash<>i.session_token_hash AND a.revoked_at IS NOT NULL)<>1
 THEN RAISE EXCEPTION 'synthetic exact target session proof mismatch'; END IF;
"""
    if billing_management:
        customers=json.loads(private_read(root,"mock_billing.json"))
        require([c["ownerId"] for c in customers]==OWNERS and all(re.fullmatch(r"[a-f0-9]{64}",c["customerId"]) for c in customers))
        admin += f"""IF (SELECT count(*) FROM genesis.prod_mock_billing_customers)<>2
 OR (SELECT count(*) FROM genesis.prod_mock_billing_events)<>6
 OR (SELECT count(*) FROM genesis.prod_mock_billing_events WHERE result='applied')<>5
 OR (SELECT count(*) FROM genesis.prod_mock_billing_events WHERE result='ignored')<>1
 OR (SELECT count(*) FROM genesis.prod_mock_billing_events WHERE source='reconcile' AND result='applied')<>2
 OR EXISTS(SELECT 1 FROM genesis.prod_mock_billing_customers c JOIN genesis.entitlements e USING(owner_id)
    WHERE e.entitlement='cloud_sync' AND (c.applied_version<>3 OR c.expected_valid_until IS DISTINCT FROM e.valid_until OR e.valid_until<=clock_timestamp()))
 OR NOT EXISTS(SELECT 1 FROM genesis.prod_mock_billing_events WHERE event_id='00000000-0000-4000-8000-000000009702' AND version=2 AND result='ignored')
 OR has_function_privilege('prod_stage_app','genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz)','EXECUTE')
 OR has_function_privilege('prod_stage_entry','genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz)','EXECUTE')
 OR has_function_privilege('prod_stage_bearer','genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz)','EXECUTE')
 OR has_any_column_privilege('prod_stage_mock_billing','genesis.entitlements','SELECT,INSERT,UPDATE,REFERENCES')
 OR has_any_column_privilege('prod_stage_mock_billing','genesis.originals','SELECT,INSERT,UPDATE,REFERENCES')
 OR has_table_privilege('prod_stage_mock_billing','genesis.prod_mock_billing_events','SELECT,INSERT,UPDATE,DELETE')
 THEN RAISE EXCEPTION 'synthetic exact mock billing reconciliation/role mismatch'; END IF;
"""
        for customer in customers:
            admin+=f"""IF NOT EXISTS(SELECT 1 FROM genesis.prod_mock_billing_customers WHERE owner_id='{customer["ownerId"]}' AND customer_ref=decode('{customer["customerId"]}','hex'))
 THEN RAISE EXCEPTION 'synthetic mock billing binding mismatch'; END IF;
"""
    if closure_management:
        admin += f"""IF (SELECT count(*) FROM genesis.prod_closure_requests)<>1
 OR EXISTS(SELECT 1 FROM genesis.accounts WHERE state<>'active')
 OR NOT EXISTS(SELECT 1 FROM genesis.prod_closure_requests WHERE owner_id='{OWNERS[0]}' AND cancelled_at>=requested_at)
 OR (SELECT count(*) FROM genesis.prod_stepup_intents i JOIN genesis.prod_stepup_grants g USING(challenge_hash,owner_id,session_token_hash)
      WHERE i.owner_id='{OWNERS[0]}' AND i.action='request-closure' AND g.consumed_at IS NOT NULL)<>1
 OR (SELECT count(*) FROM genesis.prod_stepup_intents i JOIN genesis.prod_stepup_grants g USING(challenge_hash,owner_id,session_token_hash)
      WHERE i.owner_id='{OWNERS[0]}' AND i.action='request-closure' AND g.consumed_at IS NULL)<>1
 OR (SELECT count(*) FROM genesis.prod_stepup_intents i JOIN genesis.prod_stepup_grants g USING(challenge_hash,owner_id,session_token_hash)
      WHERE i.owner_id='{OWNERS[0]}' AND i.action='cancel-closure' AND g.consumed_at IS NOT NULL)<>1
 OR has_column_privilege('prod_stage_entry','genesis.prod_closure_requests','owner_id','SELECT')
 OR has_function_privilege('prod_stage_entry','genesis.prod_apply_closure_request(bytea,bytea,bytea,text)','EXECUTE')
 OR has_function_privilege('prod_stage_app','genesis.prod_submit_closure_request(bytea,bytea,bytea)','EXECUTE')
 OR has_function_privilege('prod_stage_bearer','genesis.prod_cancel_closure_request(bytea,bytea,bytea)','EXECUTE')
 THEN RAISE EXCEPTION 'synthetic exact request-only closure state or role mismatch'; END IF;
"""
    if live_management:
        # Exact two independent owner streams, same UUIDs and operation
        # identifiers are scoped separately. No unrelated original writes.
        first,second="00000000-0000-4000-8000-000000009001","00000000-0000-4000-8000-000000009002"
        event="00000000-0000-4000-8000-000000009101"
        a_text="Confirmed private test A — é 文字 😀\r\n\x00".encode().hex()
        b_text="Confirmed private test B — é 文字 😀\r\n\x00".encode().hex()
        admin += f"""IF (SELECT count(*) FROM genesis.prod_live_broadcasts)<>11
 OR (SELECT count(*) FROM genesis.prod_live_broadcasts WHERE owner_id='{OWNERS[0]}')<>10
 OR (SELECT count(*) FROM genesis.prod_live_broadcasts WHERE owner_id='{OWNERS[1]}')<>1
 OR EXISTS(SELECT 1 FROM genesis.prod_live_broadcasts WHERE stopped_at IS NULL)
 OR (SELECT count(*) FROM genesis.prod_live_segments)<>2
 OR (SELECT count(*) FROM genesis.prod_live_receipts)<>24
 OR NOT EXISTS(SELECT 1 FROM genesis.prod_live_segments s JOIN genesis.prod_live_broadcasts b USING(owner_id,broadcast_id)
    WHERE s.owner_id='{OWNERS[0]}' AND s.broadcast_id='{first}' AND s.event_id='{event}'
      AND s.segment_utf8=decode('{a_text}','hex') AND s.sequence=1 AND b.last_sequence=1 AND b.total_bytes=octet_length(s.segment_utf8))
 OR NOT EXISTS(SELECT 1 FROM genesis.prod_live_segments s JOIN genesis.prod_live_broadcasts b USING(owner_id,broadcast_id)
    WHERE s.owner_id='{OWNERS[1]}' AND s.broadcast_id='{first}' AND s.event_id='{event}'
      AND s.segment_utf8=decode('{b_text}','hex') AND s.sequence=1 AND b.last_sequence=1 AND b.total_bytes=octet_length(s.segment_utf8))
 OR NOT EXISTS(SELECT 1 FROM genesis.prod_live_broadcasts WHERE owner_id='{OWNERS[0]}' AND broadcast_id='{second}'
       AND last_sequence=0 AND total_bytes=0 AND expires_at<=clock_timestamp())
 OR EXISTS(SELECT 1 FROM genesis.prod_live_segments s WHERE s.segment_sha256<>sha256(s.segment_utf8))
 OR (SELECT count(*) FROM genesis.prod_live_receipts WHERE kind='append' AND state='active' AND sequence=1)<>2
 OR (SELECT count(*) FROM genesis.prod_live_receipts WHERE kind='start' AND state='active' AND sequence=0)<>11
 OR (SELECT count(*) FROM genesis.prod_live_receipts WHERE kind='stop' AND state='ended')<>11
 OR EXISTS(SELECT 1 FROM genesis.prod_live_receipts r JOIN genesis.prod_live_segments s USING(owner_id,broadcast_id,event_id)
    WHERE r.segment_sha256 IS DISTINCT FROM s.segment_sha256 OR r.sequence<>s.sequence)
 OR has_table_privilege('genesis_app','genesis.prod_live_segments','SELECT,INSERT,UPDATE,DELETE')
 OR has_table_privilege('prod_stage_entry','genesis.prod_live_segments','SELECT,INSERT,UPDATE,DELETE')
 OR has_table_privilege('prod_stage_bearer','genesis.prod_live_segments','SELECT,INSERT,UPDATE,DELETE')
 OR has_table_privilege('prod_stage_search','genesis.prod_live_segments','SELECT,INSERT,UPDATE,DELETE')
 OR has_table_privilege('prod_stage_app','genesis.prod_live_segments','UPDATE,DELETE')
 THEN RAISE EXCEPTION 'synthetic private live exact consent segment or role mismatch'; END IF;
"""
    if search_management:
        admin += f"""IF (SELECT count(*) FROM genesis.search_jobs)<> (SELECT count(*) FROM genesis.originals)
 OR EXISTS(SELECT 1 FROM genesis.search_jobs WHERE state<>'indexed' OR last_error IS NOT NULL)
 OR (SELECT count(*) FROM genesis.search_projection)<>(SELECT count(*) FROM genesis.originals)
 OR EXISTS(SELECT 1 FROM genesis.search_projection p WHERE p.text_for_search IS DISTINCT FROM
   (SELECT string_agg(c.text_for_search,'' ORDER BY c.chunk_no) FROM genesis.search_chunks c WHERE c.owner_id=p.owner_id AND c.session_id=p.session_id))
 OR EXISTS(SELECT 1 FROM genesis.search_chunks WHERE octet_length(text_for_search)>16384)
 OR NOT EXISTS(SELECT 1 FROM genesis.search_jobs WHERE owner_id='{OWNERS[0]}' AND session_id='00000000-0000-4000-8000-000000000001' AND attempts=1)
 OR NOT EXISTS(SELECT 1 FROM genesis.search_jobs WHERE owner_id='{OWNERS[1]}' AND session_id='00000000-0000-4000-8000-000000000002' AND attempts=0)
 OR NOT EXISTS(SELECT 1 FROM genesis.search_projection WHERE owner_id='{OWNERS[0]}' AND session_id='00000000-0000-4000-8000-000000000001' AND right(text_for_search,1)=chr(65533))
 OR has_function_privilege('prod_stage_app','genesis.prod_next_search_owner()','EXECUTE')
 OR has_function_privilege('prod_stage_entry','genesis.prod_next_search_owner()','EXECUTE')
 OR has_function_privilege('prod_stage_bearer','genesis.prod_next_search_owner()','EXECUTE')
 OR has_column_privilege('prod_stage_search','genesis.originals','original_utf8','UPDATE')
 OR has_table_privilege('prod_stage_search','genesis.auth_sessions','SELECT,INSERT,UPDATE,DELETE')
 OR has_table_privilege('prod_stage_search','genesis.operation_receipts','SELECT,INSERT,UPDATE,DELETE')
 OR has_table_privilege('prod_stage_search','genesis.session_state','SELECT,INSERT,UPDATE,DELETE')
 THEN RAISE EXCEPTION 'synthetic search worker exact role or derived-state mismatch'; END IF;
"""
    if rate_management:
        admin += """IF (SELECT attempts FROM genesis.prod_entry_rate_window WHERE lane='dispatch')<>600
 OR (SELECT count(*) FROM genesis.prod_entry_rate_subjects WHERE lane='dispatch')>2400
 OR EXISTS(SELECT 1 FROM genesis.prod_entry_rate_subjects WHERE lane='dispatch' AND (octet_length(key_digest)<>32
     OR attempts>CASE kind WHEN 'binding' THEN 24 WHEN 'credential' THEN 48 WHEN 'owner' THEN 100 ELSE 24 END))
 OR has_column_privilege('prod_stage_entry','genesis.prod_entry_rate_subjects','key_digest','SELECT')
 OR has_function_privilege('prod_stage_app','genesis.prod_charge_entry_rate(bytea,bytea,bytea,bytea)','EXECUTE')
 OR has_function_privilege('prod_stage_bearer','genesis.prod_rate_authenticated_owner(bytea)','EXECUTE')
 THEN RAISE EXCEPTION 'synthetic exact bounded rate state/role mismatch'; END IF;
"""
    if preverify_management:
        admin += """IF (SELECT attempts FROM genesis.prod_entry_rate_window WHERE lane='preverify')<>300
 OR (SELECT count(*) FROM genesis.prod_entry_rate_subjects WHERE lane='preverify')>600
 OR EXISTS(SELECT 1 FROM genesis.prod_entry_rate_subjects WHERE lane='preverify' AND
     (octet_length(key_digest)<>32 OR kind NOT IN ('binding','credential')
      OR attempts>CASE kind WHEN 'binding' THEN 12 ELSE 24 END))
 OR has_function_privilege('prod_stage_app','genesis.prod_charge_preverify_rate(bytea,bytea)','EXECUTE')
 OR has_function_privilege('prod_stage_bearer','genesis.prod_charge_preverify_rate(bytea,bytea)','EXECUTE')
 OR has_function_privilege('prod_stage_entry','genesis.prod_charge_entry_budget(text,bytea,bytea,bytea,bytea)','EXECUTE')
 THEN RAISE EXCEPTION 'synthetic exact independent preverification rate state/role mismatch'; END IF;
"""
    if preverify_virtual:
        minute=report["preverifyEvidence"]["minuteBucket"]
        failed=report["preverifyEvidence"]["failedChallengeSha256"]
        admin += f"""IF NOT EXISTS(SELECT 1 FROM genesis.prod_entry_rate_window WHERE lane='preverify'
             AND minute_bucket={minute} AND attempts>=2)
 OR NOT EXISTS(SELECT 1 FROM genesis.prod_ceremonies WHERE challenge_hash=decode('{failed}','hex')
     AND purpose='authenticate' AND policy_version=1 AND used_at IS NULL AND attempt_count=0
     AND floor(extract(epoch FROM issued_at)/60)::bigint={minute})
 THEN RAISE EXCEPTION 'synthetic virtual bad-signature preverification witness mismatch'; END IF;
"""
    for row in originals:
        owner,session,operation,digest = (row[k] for k in ("ownerId","sessionId","operationId","textSha256"))
        admin += f"""IF NOT EXISTS(SELECT 1 FROM genesis.originals o JOIN genesis.session_state s USING(owner_id,session_id)
          JOIN genesis.operation_receipts r USING(owner_id,session_id) JOIN genesis.changes c ON c.owner_id=o.owner_id AND c.session_id=o.session_id AND c.seq=r.change_seq
          WHERE o.owner_id='{owner}' AND o.session_id='{session}' AND r.operation_id='{operation}'
          AND encode(sha256(o.original_utf8),'hex')='{digest}' AND encode(o.original_sha256,'hex')='{digest}'
          AND r.receipt->>'textSha256'='{digest}' AND r.kind='archive' AND c.kind='archived' AND s.revision=1 AND c.resource_revision=1)
        THEN RAISE EXCEPTION 'synthetic original/receipt/change/state mismatch'; END IF;
"""
    for owner,digest in evidence:
        expected_revoked = "true" if digest in revoked else "false"
        admin += f"""IF NOT EXISTS(SELECT 1 FROM genesis.auth_sessions WHERE owner_id='{owner}' AND token_hash=decode('{digest}','hex') AND (revoked_at IS NOT NULL)={expected_revoked}) THEN RAISE EXCEPTION 'synthetic revoke mismatch'; END IF;
"""
    admin += "END $$;\n"
    bearer = f"""DO $$ BEGIN
IF current_user<>'prod_stage_bearer' OR current_database()<>'mt_genesis_production_stage'
   OR host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1'
   OR (SELECT count(*) FROM public.prod_stage_marker WHERE marker='{MARKER}' AND nonce='{text(root,"nonce")}')<>1
THEN RAISE EXCEPTION 'wrong synthetic bearer observer'; END IF;
"""
    for owner,digest in evidence:
        predicate = "EXISTS" if digest in revoked else "NOT EXISTS"
        bearer += f"""IF {predicate}(SELECT 1 FROM genesis.prod_authenticate_session(decode('{digest}','hex')) WHERE account_id='{owner}')
THEN RAISE EXCEPTION 'independent synthetic bearer lookup mismatch'; END IF;
"""
    bearer += "END $$;\n"
    if billing_management:
        c=customers[0]
        admin+=f"""BEGIN;
SELECT owner_id FROM genesis.accounts WHERE owner_id='{c["ownerId"]}' FOR UPDATE;
UPDATE genesis.entitlements SET valid_until=valid_until+interval '1 day' WHERE owner_id='{c["ownerId"]}' AND entitlement='cloud_sync';
SET LOCAL ROLE genesis_prod_mock_billing_api;
DO $$ BEGIN
 IF genesis.prod_apply_mock_billing(decode('{c["customerId"]}','hex'),'00000000-0000-4000-8000-000000009799',4,sha256(convert_to('synthetic-drift','UTF8')),'reconcile','revoke',NULL) IS NOT NULL
 THEN RAISE EXCEPTION 'mock reconciliation overwrote independent source'; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT count(*) FROM genesis.prod_mock_billing_events)<>6 OR NOT EXISTS(
 SELECT 1 FROM genesis.prod_mock_billing_customers c JOIN genesis.entitlements e USING(owner_id)
 WHERE c.owner_id='{c["ownerId"]}' AND e.entitlement='cloud_sync' AND e.valid_until=c.expected_valid_until+interval '1 day')
 THEN RAISE EXCEPTION 'mock source drift was not preserved'; END IF;
END $$;
ROLLBACK;
"""
    private_create(root, "admin-verify.sql", admin.encode())
    private_create(root, "bearer-verify.sql", bearer.encode())
    summary = {k: report[k] for k in ("kind","registeredOwners","committedGrants","positiveChecks","negativeChecks")}
    private_create(root, "summary.json", json.dumps(summary, separators=(",", ":")).encode())


def main():
    operation, raw, *args = sys.argv[1:]
    root = pathlib.Path(raw)
    require(root.resolve() == root and root.parent == pathlib.Path("/tmp") and root.name.startswith("mt-production-candidate.") and root.is_dir() and not root.is_symlink())
    info = root.stat()
    require(info.st_uid == os.getuid() and stat.S_IMODE(info.st_mode) == 0o700 and text(root, "marker") == MARKER)
    if operation == "generate" and not args:
        generate(root)
    elif operation == "fixture-sql" and len(args)==len(set(args)) and set(args)<={"--search","--live","--billing"}:
        fixture_sql(root,"--search" in args,"--live" in args,"--billing" in args)
    elif operation == "descriptor" and len(args) == 3:
        descriptor(root, *args)
    elif operation in ("readiness","readiness-unavailable") and not args:
        import http.client
        probes = (
            ("entry",int(text(root,"http-port")),"/internal/v1/prod-entry/auth/challenge","POST","{}",400),
            ("archive",int(text(root,"archive-port")),"/internal/v1/prod-archive/ready","GET",None,200),
        )
        if operation=="readiness-unavailable": probes=(("archive",int(text(root,"archive-port")),"/internal/v1/prod-archive/ready","GET",None,503),)
        for scope, port, path, method, payload, expected in probes:
            connection=http.client.HTTPConnection("127.0.0.1",port,timeout=1)
            prefix=f"X-MinimalType-Production-{scope.title()}-Key"
            headers={"Host":f"minimaltype-prod-{scope}.invalid",prefix+"-Id":f"stage-{scope}",prefix:text(root,f"prod_{scope}.key")}
            if payload is not None: headers["Content-Type"]="application/json"
            try:
                connection.request(method,path,body=payload,headers=headers)
                response=connection.getresponse()
                require(response.status==expected)
                response.read(4096)
            finally: connection.close()
    elif operation == "metrics" and len(args)==1:
        records=[]
        for line in private_read(root,"server.log",2*1024*1024).splitlines():
            value=json.loads(line)
            require(set(value)=={"event","observedAt","readiness","alert","entry","archive","entryAdmission","archiveAdmission","lanes"} and value["event"]=="production_stage_metrics_v1")
            require(value["readiness"] in ("Ready","NotReadyUnavailable","NotReadyUnknown"))
            require(value["alert"] in ("none","ready","readiness_unknown","readiness_unavailable"))
            require(len(value["lanes"])==3 and {lane["lane"] for lane in value["lanes"]}=={"ArchiveLane","BearerLane","EntryLane"})
            for lane in value["lanes"]:
                require(set(lane)=={"lane","health","ageMs","workAvailable","workLeased","workQuarantined","probeLeased","probeQuarantined"})
                require(lane["health"] in ("FreshHealthy","FreshUnhealthy","UnknownHealth"))
                require(sum(lane[k] for k in ("workAvailable","workLeased","workQuarantined")) <= (2 if lane["lane"]=="ArchiveLane" else 1))
            for name in ("entry","archive"):
                counts=value[name]; admission=value[name+"Admission"]
                require(set(counts)=={"started","completed","active","2xx","4xx","503","other5xx","other","aborted","latencyBinsMs","latencyCounts"})
                require(counts["started"]==counts["completed"]+counts["active"]+counts["aborted"])
                require(counts["completed"]==sum(counts[k] for k in ("2xx","4xx","503","other5xx","other")))
                require(counts["latencyBinsMs"]==[10,50,100,500,1000] and len(counts["latencyCounts"])==6 and sum(counts["latencyCounts"])==counts["completed"]+counts["aborted"])
                require(set(admission)=={"configured","active","peak","admitted","refused"} and admission["configured"]==2 and admission["peak"]<=2)
            records.append(value)
        require(records)
        if args[0]=="unavailable":
            require(any(r["alert"]=="readiness_unavailable" and r["readiness"]=="NotReadyUnavailable" for r in records))
        elif args[0]=="recovered":
            failure=next((i for i,r in enumerate(records) if r["alert"]=="readiness_unavailable"),None)
            require(failure is not None and any(r["alert"]=="ready" and r["readiness"]=="Ready" and r["archive"]["503"]>0 for r in records[failure+1:]))
        else:
            require(False)
    elif operation == "mock-billing-ready" and not args:
        import http.client
        connection=http.client.HTTPConnection("127.0.0.1",int(text(root,"mock-billing-port")),timeout=1)
        try:
            connection.request("POST","/internal/test/mock-billing/event",body="{}",headers={"Host":"minimaltype-mock-billing.invalid","Content-Type":"application/json"})
            response=connection.getresponse(); require(response.status==403); response.read(4096)
        finally: connection.close()
    elif operation == "report-sql" and not args:
        report_sql(root)
    else:
        raise RuntimeError("invalid isolated verifier helper operation")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # Never include arbitrary/invalid report contents or secrets in diagnostics.
        sys.exit("isolated verifier fixture/evidence rejected")
