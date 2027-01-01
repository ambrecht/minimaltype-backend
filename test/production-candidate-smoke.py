"""Trusted synthetic harness smoke only, NOT WebAuthn verification.

Exercise the exact descriptor/driver interface and all five entry endpoints
for two independent preauthorized owners. No raw bearer/key/grant logs.
"""
import base64
import contextlib
import hashlib
import hmac
import datetime
import http.client
import json
import os
import pathlib
import re
import stat
import sys
import time
from urllib.parse import urlsplit


def require(condition):
    if not condition:
        raise RuntimeError("isolated transport smoke condition failed")


def private_read(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as file:
        info = os.fstat(file.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and stat.S_IMODE(info.st_mode) == 0o600 and info.st_size <= 8192)
        return file.read(8193)


def encoded(raw):
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def main():
    descriptor = pathlib.Path(os.environ["MT_ENTRY_VERIFIER_DESCRIPTOR"])
    report_path = pathlib.Path(os.environ["MT_ENTRY_VERIFIER_REPORT"])
    require(descriptor.parent == report_path.parent and descriptor.parent.parent == pathlib.Path("/tmp"))
    require(stat.S_IMODE(descriptor.parent.stat().st_mode) == 0o700 and descriptor.parent.stat().st_uid == os.getuid() and not descriptor.parent.is_symlink())
    fixture = json.loads(private_read(descriptor))
    descriptor_fields={"kind","backendCommit","contractSha256","contractPath","entryUrl","entryHost","entryKeyId","entryKey","syntheticBrowserRpId","fixtures","archiveUrl","archiveHost","archiveKeyId","archiveKey"}
    require(set(fixture)==(descriptor_fields|{"mockBilling"} if "--billing" in sys.argv[1:] else descriptor_fields))
    require(fixture["kind"] == "synthetic-production-candidate-v1" and fixture["entryHost"] == "minimaltype-prod-entry.invalid")
    require(fixture["syntheticBrowserRpId"] == "localhost" and re.fullmatch(r"[a-f0-9]{40}",fixture["backendCommit"]) is not None)
    require(hashlib.sha256(pathlib.Path(fixture["contractPath"]).read_bytes()).hexdigest() == fixture["contractSha256"])
    entry = urlsplit(fixture["entryUrl"])
    require(entry.scheme == "http" and entry.hostname == "127.0.0.1" and entry.port is not None and not entry.path and not entry.query and not entry.fragment and not entry.username)
    require(len(fixture["fixtures"]) == 2 and len({f["ownerId"] for f in fixture["fixtures"]}) == 2)

    import jsonschema
    lifecycle_schema=json.loads((pathlib.Path(fixture["contractPath"]).parent/("internal-production-lifecycle-v3.schema.json" if "--closure" in sys.argv[1:] else "internal-production-lifecycle-v2.schema.json")).read_text())
    jsonschema.Draft202012Validator.check_schema(lifecycle_schema)
    lifecycle_validator=jsonschema.Draft202012Validator(lifecycle_schema)
    positives = 0
    negatives = 0
    bearers = []
    tokens = {}
    originals = []
    expected_texts = {}
    revoked = []

    def request(path, payload, expected, wrong_key=False, token=None):
        nonlocal positives, negatives
        headers = {"Host": fixture["entryHost"], "Content-Type": "application/json",
                   "X-MinimalType-Production-Entry-Key-Id": fixture["entryKeyId"],
                   "X-MinimalType-Production-Entry-Key": "f" * 64 if wrong_key else fixture["entryKey"]}
        if token is not None: headers["Authorization"]="Bearer "+token
        # No redirect or arbitrary destination, no browser/forwarded headers.
        con = http.client.HTTPConnection("127.0.0.1", entry.port, timeout=7)
        try:
            con.request("POST", "/internal/v1/prod-entry" + path, json.dumps(payload,separators=(",",":")), headers)
            response = con.getresponse()
            require(response.status == expected and response.getheader("Cache-Control") == "no-store")
            raw = response.read(16384)
            value = json.loads(raw) if raw else None
            require(not response.getheader("Set-Cookie") and not response.getheader("Access-Control-Allow-Origin"))
        finally:
            con.close()
        if expected < 400:
            spec=lifecycle_schema["routes"].get("/internal/v1/prod-entry"+path)
            if spec is not None:
                lifecycle_validator.evolve(schema=spec["request"]).validate(payload)
                require(spec["success"]["status"]==expected)
                if spec["success"]["body"] is not None:
                    lifecycle_validator.evolve(schema=spec["success"]["body"]).validate(value)
            positives += 1
        else:
            negatives += 1
            require(set(value) == {"error","requestId","retryable"})
        return value

    def remember(value, owner):
        require(set(value) == {"accountId","accessToken","expiresAt"} and value["accountId"] == owner)
        raw = value["accessToken"]
        require(re.fullmatch(r"[A-Za-z0-9_-]{64}",raw) is not None)
        tokens.setdefault(owner, []).append(raw)
        bearers.append({"ownerId":owner,"sha256":hashlib.sha256(raw.encode()).hexdigest()})

    request("/auth/challenge", {"binding": encoded(bytes(32))}, 403, wrong_key=True)
    for index, owner in enumerate(fixture["fixtures"],1):
        require(set(owner) == {"ownerId","userHandle","onboardingGrant"})
        binding = encoded(os.urandom(32))
        starting = request("/onboard/challenge", {"grant":owner["onboardingGrant"], "binding":binding},201)
        require(starting["userHandle"] == owner["userHandle"])
        key = encoded(bytes([0x30,index]))
        credential = {"userHandle":owner["userHandle"],"id":key,"publicKey":"q80","algorithm":-7,"signCount":0,"backupEligible":False,"backupState":False,"verifiedUV":True}
        registration = {"grant":owner["onboardingGrant"],"binding":binding,"challenge":starting["challenge"],"credential":credential}
        remember(request("/onboard/complete",registration,201),owner["ownerId"])
        request("/onboard/complete",registration,401)
        login_binding = encoded(os.urandom(32))
        login = request("/auth/challenge",{"binding":login_binding},201)
        lookup = {"challenge":login["challenge"],"binding":login_binding,"credentialId":key,"userHandle":owner["userHandle"]}
        metadata = request("/auth/credential",lookup,200)
        require(metadata == {"publicKey":"q80","algorithm":-7,"signCount":0,"backupEligible":False,"backupState":False})
        request("/auth/credential",{**lookup,"userHandle":encoded(os.urandom(32))},401)
        previous = {"counter":0,"backupEligible":False,"backupState":False}
        next_state = {**previous,"counter":1}
        assertion = {"credentialId":key,"userHandle":owner["userHandle"],"previous":previous,"next":next_state,"verifiedUV":True}
        completion = {"challenge":login["challenge"],"binding":login_binding,"assertion":assertion}
        request("/auth/complete",{**completion,"ownerId":owner["ownerId"]},400)
        remember(request("/auth/complete",completion,201),owner["ownerId"])
        request("/auth/complete",completion,401)
    require(len({x["sha256"] for x in bearers}) == 4)
    archive = urlsplit(fixture["archiveUrl"])
    require(archive.scheme == "http" and archive.hostname == "127.0.0.1" and archive.port and not archive.path and not archive.query)
    def archive_request(method,path,owner=None,token=None,payload=None,expected=200,wrong_key=False,selector=True):
        nonlocal positives, negatives
        headers={"Host":fixture["archiveHost"],"X-MinimalType-Production-Archive-Key-Id":fixture["archiveKeyId"],
                 "X-MinimalType-Production-Archive-Key":fixture["entryKey"] if wrong_key else fixture["archiveKey"]}
        if token: headers["Authorization"]="Bearer "+token
        if owner and selector: headers["X-Expected-Account"]=owner
        body=None
        if payload is not None:
            headers["Content-Type"]="application/json"
            headers["Idempotency-Key"]=payload["operationId"]
            body=json.dumps(payload,ensure_ascii=False).encode()
        with contextlib.closing(http.client.HTTPConnection("127.0.0.1",archive.port,timeout=7)) as connection:
            connection.request(method,path,body=body,headers=headers)
            response=connection.getresponse()
            actual=response.read()
            require(response.status==expected and response.getheader("Cache-Control")=="no-store")
        if expected<400: positives+=1
        else: negatives+=1
        return json.loads(actual) if actual else None
    # http.client.HTTPConnection is not a context manager on all supported Python.
    archive_request("GET","/internal/v1/prod-archive/ready",wrong_key=True,expected=403)
    require(archive_request("GET","/internal/v1/prod-archive/ready")=={"status":"ok"})
    owners=list(tokens)
    for index, owner in enumerate(owners,1):
        initial, fresh=tokens[owner]
        other=owners[1-(index-1)]
        account=archive_request("GET","/api/v1/account",owner,initial,selector=False)
        require(account["accountId"]==owner)
        value={"sessionId":f"00000000-0000-4000-8000-{index:012d}","operationId":f"11111111-1111-4111-8111-{index:012d}",
            "schemaVersion":1,"text":f"Synthetic integrated stage {index} — é 文字 😀\r\n\x00","startedAt":None,"completedAt":"2026-12-29T13:24:00.000Z"}
        digest=hashlib.sha256(value["text"].encode()).hexdigest()
        receipt=archive_request("POST","/api/v1/sessions",owner,initial,value,201)
        require(receipt["textSha256"]==digest and receipt["sessionId"]==value["sessionId"] and receipt["accountId"]==owner)
        require(archive_request("POST","/api/v1/sessions",owner,fresh,value,200)==receipt)
        path="/api/v1/sessions/"+value["sessionId"]
        stored=archive_request("GET",path,owner,fresh)
        require(stored["text"]==value["text"] and stored["textSha256"]==digest)
        archive_request("GET",path,owner,tokens[other][1],expected=403)
        archive_request("GET",path,other,tokens[other][1],expected=404)
        for endpoint in ("/api/v1/sync/pull","/api/v1/sync/snapshot","/api/v1/export/snapshot"):
            require(archive_request("GET",endpoint,owner,fresh)["accountId"]==owner)
        archive_request("POST","/api/v1/auth/logout",other,initial,expected=403)
        archive_request("POST","/api/v1/auth/logout",owner,initial,expected=204)
        archive_request("GET","/api/v1/account",owner,initial,expected=401,selector=False)
        archive_request("POST","/api/v1/auth/logout",owner,initial,expected=401)
        require(archive_request("GET",path,owner,fresh)["text"]==value["text"])
        originals.append({"ownerId":owner,"sessionId":value["sessionId"],"operationId":value["operationId"],"textSha256":digest})
        expected_texts[(owner,value["sessionId"])]=value["text"].encode()
        revoked.append(hashlib.sha256(initial.encode()).hexdigest())
    if "--billing" in sys.argv[1:]:
        require(not any(flag in sys.argv[1:] for flag in ("--lifecycle","--search","--live","--rate","--preverify","--closure","--exit","--account-full")))
        billing_schema=json.loads((pathlib.Path(fixture["contractPath"]).parent/"internal-mock-billing-v1.schema.json").read_text())
        jsonschema.Draft202012Validator.check_schema(billing_schema)
        billing_validator=jsonschema.Draft202012Validator(billing_schema)
        billing=fixture["mockBilling"]; endpoint=urlsplit(billing["url"])
        require(set(billing)=={"url","host","key","customers"} and endpoint.scheme=="http" and endpoint.hostname=="127.0.0.1" and endpoint.port and not endpoint.path and not endpoint.query and not endpoint.username)
        require(billing["host"]=="minimaltype-mock-billing.invalid" and re.fullmatch(r"[a-f0-9]{64}",billing["key"]))
        require([c["ownerId"] for c in billing["customers"]]==owners)
        customers={c["ownerId"]:c["customerId"] for c in billing["customers"]}
        require(len(set(customers.values()))==2 and all(re.fullmatch(r"[a-f0-9]{64}",c) for c in customers.values()))
        def signed_request(payload,expected=200,result=None,timestamp=None,wrong_key=False,tamper=False,duplicate=False):
            nonlocal positives,negatives
            raw=payload if isinstance(payload,bytes) else json.dumps(payload,separators=(",",":"),ensure_ascii=False).encode()
            stamp=str(int(time.time()) if timestamp is None else timestamp)
            secret=(("1" if billing["key"][0]=="0" else "0")+billing["key"][1:] if wrong_key else billing["key"]).encode()
            signature=hmac.new(secret,b"minimaltype.mock.billing.v1\x00"+stamp.encode()+b"\x00"+raw,hashlib.sha256).hexdigest()
            if tamper: raw+=b" "
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1",endpoint.port,timeout=7)) as connection:
                connection.putrequest("POST","/internal/test/mock-billing/event",skip_host=True)
                for name,value in (("Host",billing["host"]),("Content-Type","application/json"),("Content-Length",str(len(raw))),
                    ("X-Mock-Billing-Timestamp",stamp),("X-Mock-Billing-Signature",signature)):
                    connection.putheader(name,value)
                if duplicate: connection.putheader("X-Mock-Billing-Signature",signature)
                connection.endheaders(raw)
                response=connection.getresponse(); value=json.loads(response.read(4096))
                require(response.status==expected and response.getheader("Cache-Control")=="no-store")
            if expected==200:
                positives+=1; billing_validator.evolve(schema=billing_schema["$defs"]["Event"]).validate(payload)
                billing_validator.evolve(schema=billing_schema["$defs"]["Receipt"]).validate(value)
                require(value=={"result":result})
            else:
                negatives+=1; require(set(value)=={"error","requestId","retryable"})
        def event(who,number,version,state,deadline=None,source="webhook"):
            return {"eventId":f"00000000-0000-4000-8000-{number:012d}","customerId":customers[who],"version":version,"source":source,"state":state,"validUntil":deadline}
        def wire_date(delta):
            return (datetime.datetime.now(datetime.timezone.utc)+delta).strftime("%Y-%m-%dT%H:%M:%SZ")
        a,b=owners; live_a=tokens[a][1]; live_b=tokens[b][1]
        def assert_capability(who,token,allowed):
            account=archive_request("GET","/api/v1/account",who,token,selector=False)
            require(("cloud_sync" in account["entitlements"])==allowed)
            row=next(row for row in originals if row["ownerId"]==who)
            original=expected_texts[(who,row["sessionId"])]
            payload={"sessionId":row["sessionId"],"operationId":row["operationId"],"schemaVersion":1,"text":original.decode(),
                     "startedAt":None,"completedAt":"2026-12-29T13:24:00.000Z"}
            archive_request("POST","/api/v1/sessions",who,token,payload,200 if allowed else 403)
            archive_request("GET","/api/v1/sync/pull",who,token,expected=200 if allowed else 403)
            retained=archive_request("GET","/api/v1/sessions/"+row["sessionId"],who,token)
            require(retained["text"].encode()==original and retained["textSha256"]==row["textSha256"])
            exported=archive_request("GET","/api/v1/export/snapshot",who,token)
            require(exported["accountId"]==who and any(item["sessionId"]==row["sessionId"] and item["text"].encode()==original for item in exported["sessions"]))
            # Independent private account artifact bytes/hash continue to
            # export even during real revoked/expired mock entitlement.
            headers={"Host":fixture["archiveHost"],"X-MinimalType-Production-Archive-Key-Id":fixture["archiveKeyId"],"X-MinimalType-Production-Archive-Key":fixture["archiveKey"],"X-Expected-Account":who,"Authorization":"Bearer "+token}
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1",archive.port,timeout=7)) as connection:
                connection.request("GET","/api/v2/export/account",headers=headers)
                response=connection.getresponse(); raw=response.read(65536)
                require(response.status==200 and response.getheader("Cache-Control")=="no-store" and len(raw)<65536)
            lines=raw.splitlines(keepends=True); footer=json.loads(lines[-1])
            require(footer["type"]=="completion" and hashlib.sha256(b"".join(lines[:-1])).hexdigest()==footer["sha256"])
            fragments=[json.loads(line) for line in lines[:-1] if json.loads(line).get("type")=="originalFragment"]
            # Exact existing NDJSON originalFragment, no derived substitute.
            require(len(fragments)==1)
            item=fragments[0]
            received=base64.urlsafe_b64decode(item["bytesBase64Url"]+"="*((4-len(item["bytesBase64Url"])%4)%4))
            require(item["sessionId"]==row["sessionId"] and received==original and item["textSha256"]==row["textSha256"])
        revoke=event(a,9701,1,"revoke")
        signed_request(revoke,403,wrong_key=True)
        signed_request(revoke,403,tamper=True)
        signed_request(revoke,403,timestamp=int(time.time())-301)
        signed_request(revoke,403,timestamp=int(time.time())+301)
        signed_request(revoke,403,duplicate=True)
        signed_request(b'{"broken":',400)
        signed_request({**revoke,"ownerId":b},400)
        unknown=next(format(n,"064x") for n in range(3) if format(n,"064x") not in customers.values())
        signed_request({**revoke,"customerId":unknown},403)
        signed_request(revoke,result="applied")
        signed_request(revoke,result="replayed")
        signed_request({**revoke,"source":"reconcile"},403)
        assert_capability(a,live_a,False)
        assert_capability(b,live_b,True)
        future=wire_date(datetime.timedelta(days=1))
        restored=event(a,9703,3,"grant",future,"reconcile")
        signed_request(restored,result="applied")
        signed_request(event(a,9702,2,"revoke"),result="ignored")
        signed_request(event(a,9704,3,"revoke"),403)
        # Exact globally duplicated event ID cannot bind another owner.
        signed_request({**restored,"customerId":customers[b]},403)
        assert_capability(a,live_a,True)
        past=wire_date(datetime.timedelta(hours=-1))
        signed_request(event(b,9711,1,"grant",past),result="applied")
        assert_capability(b,live_b,False)
        signed_request(event(b,9712,2,"revoke"),result="applied")
        assert_capability(b,live_b,False)
        signed_request(event(b,9713,3,"grant",future,"reconcile"),result="applied")
        assert_capability(b,live_b,True)
        assert_capability(a,live_a,True)
    if "--search" in sys.argv[1:]:
        search_schema=json.loads((pathlib.Path(fixture["contractPath"]).parent/"internal-production-search-v2.schema.json").read_text())
        jsonschema.Draft202012Validator.check_schema(search_schema)
        search_validator=jsonschema.Draft202012Validator(search_schema)
        def search_request(path,owner,token,payload,expected=200,wrong_key=False):
            nonlocal positives,negatives
            headers={"Host":fixture["archiveHost"],"X-MinimalType-Production-Archive-Key-Id":fixture["archiveKeyId"],
                     "X-MinimalType-Production-Archive-Key":fixture["entryKey"] if wrong_key else fixture["archiveKey"],
                     "Content-Type":"application/json","X-Expected-Account":owner}
            if token: headers["Authorization"]="Bearer "+token
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1",archive.port,timeout=7)) as connection:
                connection.request("POST",path,body=json.dumps(payload,separators=(",",":")),headers=headers)
                response=connection.getresponse(); raw=response.read(32768)
                require(response.status==expected and response.getheader("Cache-Control")=="no-store")
            if expected<400:
                spec=search_schema["routes"][path]; search_validator.evolve(schema=spec["request"]).validate(payload)
                require(spec["success"]["status"]==expected)
                positives+=1
                if expected==200:
                    value=json.loads(raw)
                    search_validator.evolve(schema=spec["success"]["body"]).validate(value)
                    require(set(value)=={"sessionIds","nextAfterSessionId","pending","failed"})
                    return value
                require(not raw)
            else: negatives+=1
        a,b=owners; live_a=tokens[a][1]; live_b=tokens[b][1]
        q={"query":"stage 1","limit":1,"afterSessionId":None}
        first,second=originals[0]["sessionId"],originals[1]["sessionId"]
        search_request("/api/v2/search",a,live_b,q,403)
        search_request("/api/v2/search",a,None,q,401)
        search_request("/api/v2/search",a,live_a,q,403,wrong_key=True)
        search_request("/api/v2/search",a,live_a,{**q,"ownerId":b},400)
        search_request("/api/v2/search",a,live_a,{**q,"limit":101},400)
        search_request("/api/v2/search",a,live_a,{**q,"query":"\x00"},400)
        search_request("/api/v2/search/rebuild",a,live_a,{"sessionId":second},404)
        for _ in range(60):
            found=search_request("/api/v2/search",a,live_a,q)
            if found["sessionIds"]==[first] and not found["pending"]: break
            time.sleep(.1)
        else: raise RuntimeError("actual owner search did not retry")
        require(not found["failed"] and found["nextAfterSessionId"] is None)
        for _ in range(30):
            failed=search_request("/api/v2/search",b,live_b,{**q,"query":"stage 2"})
            if failed["failed"]: break
            time.sleep(.1)
        else: raise RuntimeError("actual exhausted job not visible")
        require(failed["sessionIds"]==[] and not failed["pending"])
        require(search_request("/api/v2/search",b,live_b,q)["sessionIds"]==[])
        search_request("/api/v2/search/rebuild",b,live_b,{"sessionId":second},204)
        search_request("/api/v2/search/rebuild",a,live_a,{"sessionId":first},204)
        for who,token,query,session in ((a,live_a,"stage 1",first),(b,live_b,"stage 2",second)):
            for _ in range(60):
                result=search_request("/api/v2/search",who,token,{**q,"query":query})
                if result["sessionIds"]==[session] and not result["pending"] and not result["failed"]: break
                time.sleep(.1)
            else: raise RuntimeError("actual rebuild not recovered")
            require(search_request("/api/v2/search",who,token,{**q,"query":query,"afterSessionId":session})["sessionIds"]==[])
            stored=archive_request("GET","/api/v1/sessions/"+session,who,token)
            require(stored["text"].encode()==expected_texts[(who,session)])
        require(search_request("/api/v2/search",b,live_b,q)["sessionIds"]==[])
    if "--exit" in sys.argv[1:]:
        # Real archive HTTP pages; no service HMAC key is exposed to the child.
        # Independently reassemble exact bytes and descriptor chain, verify
        # frozen append and token purpose/foreign rejection.
        owner,other=owners
        live=tokens[owner][1]; foreign=tokens[other][1]
        def save_extra(number,text):
            value={"sessionId":f"00000000-0000-4000-8000-{number:012d}","operationId":f"11111111-1111-4111-8111-{number:012d}","schemaVersion":1,"text":text,"startedAt":None,"completedAt":"2026-12-29T13:24:00.000Z"}
            receipt=archive_request("POST","/api/v1/sessions",owner,live,value,201)
            digest=hashlib.sha256(text.encode()).hexdigest()
            require(receipt["textSha256"]==digest)
            originals.append({"ownerId":owner,"sessionId":value["sessionId"],"operationId":value["operationId"],"textSha256":digest})
            expected_texts[(owner,value["sessionId"])]=text.encode()
            return value["sessionId"],text.encode()
        def get_page(page=None,who=owner,token=live,expected=200):
            suffix="?page="+page if page is not None else ""
            return archive_request("GET","/api/v2/export/originals"+suffix,who,token,expected=expected)
        def framed(domain,fields):
            return hashlib.sha256(domain.encode()+b"\0"+b"\0".join(str(x).encode("ascii") for x in fields)).digest()
        def decode_bytes(value):
            result=base64.urlsafe_b64decode(value+"="*((4-len(value)%4)%4))
            require(encoded(result)==value)
            return result
        expected={originals[0]["sessionId"]:"Synthetic integrated stage 1 — é 文字 😀\r\n\x00".encode()}
        session,raw=save_extra(9001,"Q"*262143+"😀é\r\n"+"Z"*40000)
        expected[session]=raw
        initial=get_page()
        require(initial["nextPage"] and int(initial["totalOriginals"])==2 and initial["completion"] is None)
        firstnext=initial["nextPage"]
        donor=get_page(firstnext)
        get_page(firstnext,other,foreign,410)
        require(get_page(firstnext)==donor)
        later_session,later_raw=save_extra(9002,"Appended after frozen exit — Grüße")
        def verify(first,expected):
            fields=["accountId","epoch","highWater","totalOriginals","maximumOriginalSequence"]
            identity=[first[k] for k in fields]; require(identity[0]==owner and int(identity[3])==len(expected))
            chain=framed("minimaltype.export.original-manifest.v2",identity)
            complete={}; pending=None; last_seq=0; pages=0; page=first
            while True:
                pages+=1; require(pages<=20 and [page[k] for k in fields]==identity and page["schemaVersion"]==2)
                total_raw=0; require(len(page["fragments"])<=100)
                for fragment in page["fragments"]:
                    raw=decode_bytes(fragment["bytesBase64Url"]); total_raw+=len(raw)
                    require(hashlib.sha256(raw).hexdigest()==fragment["fragmentSha256"])
                    descriptor=[fragment[k] for k in ("sessionId","archiveSequence","schemaVersion","byteLength","utf16Units","textSha256","startedAt","completedAt","archivedAt")]
                    if descriptor[6] is None: descriptor[6]="-"
                    sid=descriptor[0]; seq=int(descriptor[1]); offset=int(fragment["offset"]); length=int(descriptor[3])
                    require(sid in expected and sid not in complete and seq>last_seq)
                    if pending is None:
                        require(offset==0)
                        pending=(descriptor,bytearray())
                    previous,body=pending
                    require(previous==descriptor and offset==len(body) and len(body)+len(raw)<=length)
                    body.extend(raw)
                    if len(body)==length:
                        require(bytes(body)==expected[sid] and hashlib.sha256(body).hexdigest()==descriptor[5])
                        require(len(body.decode("utf8").encode("utf-16-le"))//2==int(descriptor[4]))
                        leaf=framed("minimaltype.export.original-record.v2",descriptor)
                        chain=hashlib.sha256(b"minimaltype.export.original-chain.v2\0"+chain+leaf).digest()
                        complete[sid]=bytes(body); pending=None; last_seq=seq
                require(total_raw<=262144 and int(page["completedOriginals"])==len(complete) and page["chainSha256"]==chain.hex())
                if page["completion"] is not None:
                    require(page["nextPage"] is None and pending is None and complete==expected and last_seq==int(identity[4]))
                    token=page["completion"]; pieces=token.split(".")
                    require(len(pieces)==3 and pieces[0]=="oc2" and len(decode_bytes(pieces[2]))==32)
                    claims=decode_bytes(pieces[1]).decode("ascii").split("|")
                    require(len(claims)==12 and claims[0]==owner and claims[1]==identity[1] and claims[2]==identity[2] and claims[3]==identity[4] and claims[4]==identity[3] and claims[5]==identity[3] and claims[6]==identity[4] and claims[7:10]==["-","-","-"] and decode_bytes(claims[10])==chain)
                    get_page(token,expected=410)
                    break
                require(page["nextPage"] and page["completion"] is None)
                page=get_page(page["nextPage"])
            require(pages>=2)
        verify(initial,expected)
        expected[later_session]=later_raw
        verify(get_page(),expected)
        # Exact completion token cannot confer sync/s1 or upload authority;
        # per-page owner scope already proved by a live foreign donor.
    if "--account-full" in sys.argv[1:]:
        import collections
        import jsonschema
        account_schema=json.loads((pathlib.Path(fixture["contractPath"]).parent/"internal-account-export-ndjson-v1.schema.json").read_text())
        jsonschema.Draft202012Validator.check_schema(account_schema)
        account_validator=jsonschema.Draft202012Validator(account_schema)
        before=set(pathlib.Path("/tmp").glob("mt-account-export.*"))
        def download(owner,token,expected=200,path="/api/v2/export/account",extra=None):
            nonlocal positives,negatives
            headers={"Host":fixture["archiveHost"],"X-MinimalType-Production-Archive-Key-Id":fixture["archiveKeyId"],
                     "X-MinimalType-Production-Archive-Key":fixture["archiveKey"],"X-Expected-Account":owner,"Authorization":"Bearer "+token}
            if extra: headers.update(extra)
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1",archive.port,timeout=60)) as connection:
                connection.request("GET",path,headers=headers)
                response=connection.getresponse(); body=response.read(64*1024*1024+1)
                require(response.status==expected and response.getheader("Cache-Control")=="no-store" and len(body)<=64*1024*1024)
                if expected==200:
                    require(response.getheader("Content-Type")=="application/x-ndjson; charset=utf-8" and response.getheader("Content-Disposition")=='attachment; filename="minimaltype-account-export.ndjson"')
                    positives+=1
                else:
                    require(set(json.loads(body))=={"error","requestId","retryable"})
                    negatives+=1
            return body
        for owner in owners:
            live=tokens[owner][1]; other=owners[1-owners.index(owner)]
            body=download(owner,live)
            lines=body.splitlines(keepends=True)
            require(all(line.endswith(b"\n") for line in lines))
            rows=[json.loads(line) for line in lines]
            for row in rows: account_validator.validate(row)
            header,footer=rows[0],rows[-1]
            require(set(header)=={"type","schemaVersion","accountId","epoch","highWater","timestampEncoding"} and header["type"]=="header" and header["accountId"]==owner and header["timestampEncoding"]=="UTC-microseconds-with-era")
            require(set(footer)=={"type","schemaVersion","accountId","epoch","highWater","recordCount","precedingBytes","counts","sha256"} and footer["type"]=="completion" and all(footer[k]==header[k] for k in ("accountId","epoch","highWater","schemaVersion")))
            require(int(footer["recordCount"])==len(rows)-1 and int(footer["precedingBytes"])==len(b"".join(lines[:-1])) and hashlib.sha256(b"".join(lines[:-1])).hexdigest()==footer["sha256"])
            counts=collections.Counter(row["type"] for row in rows[:-1])
            require(dict(counts)==footer["counts"] and counts["header"]==1 and counts["account"]==1 and counts["entitlement"]==(2 if "--live" in sys.argv[1:] else 1))
            actual={}
            for row in rows[1:-1]:
                category=row["type"]
                if category=="originalFragment":
                    require(set(row)=={"type","sessionId","schemaVersion","archiveSequence","byteLength","utf16Units","textSha256","startedAt","completedAt","archivedAt","offset","bytesBase64Url","fragmentSha256"})
                    key=(owner,row["sessionId"]); require(key in expected_texts)
                    raw=base64.urlsafe_b64decode(row["bytesBase64Url"]+"="*((4-len(row["bytesBase64Url"])%4)%4))
                    require(encoded(raw)==row["bytesBase64Url"] and hashlib.sha256(raw).hexdigest()==row["fragmentSha256"])
                    existing=actual.setdefault(key,bytearray())
                    require(len(existing)==int(row["offset"]) and len(raw)<=131072)
                    existing.extend(raw)
                    require(int(row["byteLength"])==len(expected_texts[key]) and hashlib.sha256(expected_texts[key]).hexdigest()==row["textSha256"])
                elif category=="account":
                    require(set(row)=={"type","accountId","state","createdAt","epoch","highWater"} and row["accountId"]==owner and row["epoch"]==header["epoch"])
                elif category=="entitlement":
                    require(set(row)=={"type","entitlement","validUntil"} and row["entitlement"] in (("cloud_sync","live_publish") if "--live" in sys.argv[1:] else ("cloud_sync",)))
                elif category=="sessionState":
                    require(set(row)=={"type","sessionId","revision","trashedAt","title","tags","status","metadataVersion","extensions"} and (owner,row["sessionId"]) in expected_texts)
                elif category=="receipt":
                    require(set(row)=={"type","operationId","sessionId","kind","changeSequence","committedAt","textSha256","originalRevision","result","schemaVersion","completedAt"} and (owner,row["sessionId"]) in expected_texts)
                elif category=="change":
                    require(set(row)=={"type","sequence","kind","sessionId","revisionId","resourceRevision","createdAt"} and (owner,row["sessionId"]) in expected_texts)
                else:
                    raise RuntimeError("unexpected account category")
            expected={k:v for k,v in expected_texts.items() if k[0]==owner}
            require({k:bytes(v) for k,v in actual.items()}==expected)
            require(counts["sessionState"]==counts["receipt"]==counts["change"]==len(expected))
            download(owner,tokens[other][1],403)
            download(owner,tokens[owner][0],401)
            download(owner,live,400,path="/api/v2/export/account?page=foreign")
            download(owner,live,400,extra={"Range":"bytes=0-31"})
        # Early client close: do not claim a complete download; private
        # artifact must disappear after actual response callback/connection exit.
        owner=owners[0]
        headers={"Host":fixture["archiveHost"],"X-MinimalType-Production-Archive-Key-Id":fixture["archiveKeyId"],
                 "X-MinimalType-Production-Archive-Key":fixture["archiveKey"],"X-Expected-Account":owner,"Authorization":"Bearer "+tokens[owner][1]}
        with contextlib.closing(http.client.HTTPConnection("127.0.0.1",archive.port,timeout=60)) as connection:
            connection.request("GET","/api/v2/export/account",headers=headers)
            response=connection.getresponse()
            require(response.status==200 and response.read(1)==b"{")
            response.close()
        for _ in range(50):
            if not (set(pathlib.Path("/tmp").glob("mt-account-export.*"))-before): break
            time.sleep(.02)
        require(not (set(pathlib.Path("/tmp").glob("mt-account-export.*"))-before))
        positives+=1
    private_path="/api/v2/live/private-test"
    live_a,live_b=tokens[owners[0]][1],tokens[owners[1]][1]
    first="00000000-0000-4000-8000-000000009001"
    second="00000000-0000-4000-8000-000000009002"
    event="00000000-0000-4000-8000-000000009101"
    def live_op(number): return f"00000000-0000-4000-8000-{number:012d}"
    start={"operationId":live_op(9201),"broadcastId":first,"visibility":"private-test","confirmed":True}
    if "--live" not in sys.argv[1:]:
        archive_request("POST",private_path+"/start",owners[0],live_a,start,404)
    else:
        live_schema=json.loads((pathlib.Path(fixture["contractPath"]).parent/"internal-production-private-live-v2.schema.json").read_text())
        jsonschema.Draft202012Validator.check_schema(live_schema)
        live_validator=jsonschema.Draft202012Validator(live_schema)
        def live_request(path,who,token,payload,expected=201):
            value=archive_request("POST",private_path+path,who,token,payload,expected)
            if expected<400:
                live_validator.evolve(schema=live_schema["routes"][private_path+path]["request"]).validate(payload)
                live_validator.evolve(schema=live_schema["$defs"]["Receipt"]).validate(value)
                require(set(value)=={"broadcastId","eventId","sequence","state","visibility","textSha256"} and value["visibility"]=="private-test")
            return value
        a,b=owners
        live_request("/start",a,live_a,{**start,"confirmed":False},400)
        live_request("/start",a,live_a,{**start,"visibility":"public"},400)
        live_request("/start",a,live_b,start,403)
        live_request("/start",a,tokens[a][0],start,401)
        first_receipt=live_request("/start",a,live_a,start)
        require(first_receipt["sequence"]=="0" and first_receipt["state"]=="active")
        require(live_request("/start",a,live_a,start,200)==first_receipt)
        live_request("/start",a,live_a,{**start,"operationId":live_op(9299),"broadcastId":second},409)
        text_a="Confirmed private test A — é 文字 😀\r\n\x00"
        text_b="Confirmed private test B — é 文字 😀\r\n\x00"
        append={"operationId":live_op(9202),"broadcastId":first,"eventId":event,"text":text_a,"confirmed":True}
        live_request("/append",a,live_b,append,403)
        live_request("/append",b,live_b,append,409) # owner B has no broadcast yet
        live_request("/append",a,live_a,{**append,"confirmed":False},400)
        live_request("/append",a,live_a,{**append,"text":"x"*5001},400)
        first_event=live_request("/append",a,live_a,append)
        require(first_event["sequence"]=="1" and first_event["eventId"]==event and first_event["textSha256"]==hashlib.sha256(text_a.encode()).hexdigest())
        require(live_request("/append",a,live_a,append,200)==first_event)
        live_request("/append",a,live_a,{**append,"text":"different"},409)
        live_request("/append",a,live_a,{**append,"operationId":live_op(9298)},409)
        # Same broadcast/event/op IDs legitimately separate by owner.
        second_receipt=live_request("/start",b,live_b,start)
        require(second_receipt==first_receipt)
        second_event=live_request("/append",b,live_b,{**append,"text":text_b})
        require(second_event["sequence"]=="1" and second_event["textSha256"]==hashlib.sha256(text_b.encode()).hexdigest())
        stop={"operationId":live_op(9203),"broadcastId":first}
        stop_a=live_request("/stop",a,live_a,stop)
        require(stop_a["state"]=="ended" and stop_a["sequence"]=="1")
        require(live_request("/stop",a,live_a,stop,200)==stop_a)
        live_request("/append",a,live_a,append,409)
        live_request("/append",a,live_a,{**append,"operationId":live_op(9297),"eventId":live_op(9296)},409)
        live_request("/start",a,live_a,start,409)
        # A separate synthetic two-second broadcast deadline; no public
        # timers or changes to the production 15-minute cap.
        expire_start={**start,"operationId":live_op(9204),"broadcastId":second}
        require(live_request("/start",a,live_a,expire_start)["state"]=="active")
        time.sleep(2.2)
        live_request("/append",a,live_a,{**append,"operationId":live_op(9205),"broadcastId":second},409)
        require(live_request("/stop",a,live_a,{"operationId":live_op(9206),"broadcastId":second})["sequence"]=="0")
        # Actual retained broadcast cap, with explicit fresh consent and
        # stop for each empty synthetic stream. No automated purge/cap bypass.
        for n in range(8):
            extra=live_op(9300+n)
            start_empty={"operationId":live_op(9400+2*n),"broadcastId":extra,"visibility":"private-test","confirmed":True}
            require(live_request("/start",a,live_a,start_empty)["sequence"]=="0")
            require(live_request("/stop",a,live_a,{"operationId":live_op(9401+2*n),"broadcastId":extra})["sequence"]=="0")
        live_request("/start",a,live_a,{**start,"operationId":live_op(9499),"broadcastId":live_op(9399)},409)
        # B's separately seeded five-second entitlement expires after
        # actual start. Check real account, then deny publish but allow stop.
        for _ in range(60):
            account=archive_request("GET","/api/v1/account",b,live_b,selector=False)
            if "live_publish" not in account["entitlements"]: break
            time.sleep(.1)
        else: raise RuntimeError("actual paid fixture did not expire")
        live_request("/append",b,live_b,{**append,"text":text_b},403)
        live_request("/start",b,live_b,{**start,"operationId":live_op(9295),"broadcastId":second},403)
        stop_b=live_request("/stop",b,live_b,stop)
        require(stop_b["state"]=="ended" and stop_b["sequence"]=="1")
        archive_request("GET",private_path+"/stream",a,live_a,expected=404)
        for who,token,row in ((a,live_a,originals[0]),(b,live_b,originals[1])):
            stored=archive_request("GET","/api/v1/sessions/"+row["sessionId"],who,token)
            require(stored["text"].encode()==expected_texts[(who,row["sessionId"])])
    # Actual candidate lifecycle route composition, based on previously
    # tested SQL transitions. The driver asserts trusted-result metadata;
    # independent browser cryptographic verification is a separate gate.
    if "--lifecycle" in sys.argv[1:]:
        first=fixture["fixtures"][0]; owner=first["ownerId"]; current=tokens[owner][1]
        other=tokens[owners[1]][1]
        original_key=encoded(bytes([0x30,1]))
        new_key=encoded(bytes([0x31,1]))
        def prepare(action,target,credential,token):
            binding=encoded(os.urandom(32))
            target_field="targetSessionId" if action=="revoke-session" else "targetCredentialId"
            intent={"binding":binding,"action":action,target_field:target}
            issue=request("/stepup/challenge",intent,201,token=token)
            check={**intent,"challenge":issue["challenge"],"credentialId":credential,"userHandle":first["userHandle"]}
            metadata=request("/stepup/credential",check,200,token=token)
            request("/stepup/credential",check,401,token=other)
            prev={"counter":metadata["signCount"],"backupEligible":metadata["backupEligible"],"backupState":metadata["backupState"]}
            assertion={"credentialId":credential,"userHandle":first["userHandle"],"previous":prev,"next":{**prev,"counter":prev["counter"]+1},"verifiedUV":True}
            payload={**intent,"challenge":issue["challenge"],"assertion":assertion}
            if action!="revoke-all":
                substituted={k:v for k,v in payload.items() if k!=target_field}
                request("/stepup/complete",{**substituted,"action":"revoke-all","targetCredentialId":None},401,token=token)
            proof=request("/stepup/complete",payload,201,token=token)
            require(proof["accountId"]==owner and len(proof["proof"])==64)
            request("/stepup/complete",payload,401,token=token)
            return binding,proof["proof"]
        def list_credentials(token,expected=200,path="/internal/v1/prod-entry/credentials"):
            nonlocal positives,negatives
            headers={"Host":fixture["entryHost"],"X-MinimalType-Production-Entry-Key-Id":fixture["entryKeyId"],"X-MinimalType-Production-Entry-Key":fixture["entryKey"]}
            if token: headers["Authorization"]="Bearer "+token
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1",entry.port,timeout=7)) as connection:
                connection.request("GET",path,headers=headers)
                response=connection.getresponse(); value=json.loads(response.read())
                require(response.status==expected and response.getheader("Cache-Control")=="no-store")
            if expected<400:
                positives+=1
                require(set(value)=={"credentials"} and all(set(row)=={"credentialId","createdAt","current"} for row in value["credentials"]))
                return {row["credentialId"]:row["current"] for row in value["credentials"]}
            negatives+=1
            require(set(value)=={"error","requestId","retryable"})
        # A separate actual signed-result login gives the first owner two
        # active sessions backed by the same credential. Revoke only one.
        login_binding=encoded(os.urandom(32))
        login=request("/auth/challenge",{"binding":login_binding},201)
        metadata=request("/auth/credential",{"challenge":login["challenge"],"binding":login_binding,
            "credentialId":original_key,"userHandle":first["userHandle"]},200)
        prev={"counter":metadata["signCount"],"backupEligible":False,"backupState":False}
        issued=request("/auth/complete",{"binding":login_binding,"challenge":login["challenge"],"assertion":{
            "credentialId":original_key,"userHandle":first["userHandle"],"previous":prev,
            "next":{**prev,"counter":prev["counter"]+1},"verifiedUV":True}},201)
        remember(issued,owner)
        target_token=issued["accessToken"]
        def list_sessions(token,expected=200,path="/internal/v1/prod-entry/sessions"):
            nonlocal positives,negatives
            headers={"Host":fixture["entryHost"],"X-MinimalType-Production-Entry-Key-Id":fixture["entryKeyId"],"X-MinimalType-Production-Entry-Key":fixture["entryKey"]}
            if token: headers["Authorization"]="Bearer "+token
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1",entry.port,timeout=7)) as connection:
                connection.request("GET",path,headers=headers)
                response=connection.getresponse(); value=json.loads(response.read())
                require(response.status==expected and response.getheader("Cache-Control")=="no-store")
            if expected<400:
                positives+=1
                lifecycle_validator.evolve(schema=lifecycle_schema["$defs"]["SessionListResponse"]).validate(value)
                require(set(value)=={"sessions"} and 1<=len(value["sessions"])<=100)
                require(sum(row["current"] is True for row in value["sessions"])==1)
                require(all(set(row)=={"sessionId","credentialId","createdAt","expiresAt","current"} and
                    re.fullmatch(r"[A-Za-z0-9_-]{21}[AQgw]",row["sessionId"]) and
                    len(base64.urlsafe_b64decode(row["sessionId"]+"=="))==16 and
                    row["createdAt"]<row["expiresAt"] for row in value["sessions"]))
                return {row["sessionId"]:row for row in value["sessions"]}
            negatives+=1
            require(set(value)=={"error","requestId","retryable"})
        own=list_sessions(current); target_own=list_sessions(target_token); foreign=list_sessions(other)
        require(len(own)==len(target_own)==2 and len(foreign)==1 and set(own)==set(target_own) and not set(own)&set(foreign))
        reference=next(key for key,row in own.items() if not row["current"])
        current_ref=next(key for key,row in own.items() if row["current"])
        foreign_ref=next(iter(foreign))
        require(target_own[reference]["current"] and not target_own[current_ref]["current"])
        require(all(row["credentialId"]==original_key for row in own.values()))
        list_sessions(None,401)
        list_sessions(current,400,path="/internal/v1/prod-entry/sessions?owner=foreign")
        for wrong in (current_ref,foreign_ref):
            request("/stepup/challenge",{"binding":encoded(os.urandom(32)),"action":"revoke-session","targetSessionId":wrong},401,token=current)
        require(list_sessions(other)==foreign)
        session_binding,session_proof=prepare("revoke-session",reference,original_key,current)
        session_revoke={"binding":session_binding,"proof":session_proof,"targetSessionId":reference}
        request("/revoke-session",{**session_revoke,"targetSessionId":current_ref},401,token=current)
        request("/revoke-session",{**session_revoke,"targetSessionId":foreign_ref},401,token=current)
        request("/revoke-session",session_revoke,401,token=other)
        request("/revoke-all",{"binding":session_binding,"proof":session_proof},401,token=current)
        require(list_sessions(target_token)==target_own and list_sessions(other)==foreign)
        require(request("/revoke-session",session_revoke,200,token=current)=={"revokedSessions":1})
        revoked.append(hashlib.sha256(target_token.encode()).hexdigest())
        request("/revoke-session",session_revoke,401,token=current)
        list_sessions(target_token,401)
        require(list_sessions(current)=={current_ref:own[current_ref]} and list_sessions(other)==foreign)
        archive_request("GET","/api/v1/account",owner,target_token,selector=False,expected=401)
        archive_request("GET","/api/v1/sessions/"+originals[0]["sessionId"],owner,current)
        require(list_credentials(current)=={original_key:True})
        require(list_credentials(other)=={encoded(bytes([0x30,2])):True})
        list_credentials(None,401)
        list_credentials(current,400,path="/internal/v1/prod-entry/credentials?owner=foreign")
        request("/stepup/challenge",{"binding":encoded(os.urandom(32)),"action":"add-credential","targetCredentialId":None},401)
        if "--closure" in sys.argv[1:]:
            def closure_status(token,expected=200,path="/internal/v1/prod-entry/closure"):
                nonlocal positives,negatives
                headers={"Host":fixture["entryHost"],"X-MinimalType-Production-Entry-Key-Id":fixture["entryKeyId"],"X-MinimalType-Production-Entry-Key":fixture["entryKey"]}
                if token: headers["Authorization"]="Bearer "+token
                with contextlib.closing(http.client.HTTPConnection("127.0.0.1",entry.port,timeout=7)) as connection:
                    connection.request("GET",path,headers=headers)
                    response=connection.getresponse(); value=json.loads(response.read())
                    require(response.status==expected and response.getheader("Cache-Control")=="no-store")
                if expected==200:
                    positives+=1
                    lifecycle_validator.evolve(schema=lifecycle_schema["$defs"]["ClosureStatus"]).validate(value)
                    return value
                negatives+=1
            require(closure_status(current)["status"]=="none" and closure_status(other)["status"]=="none")
            closure_status(None,401)
            closure_status(current,400,path="/internal/v1/prod-entry/closure?owner=foreign")
            cb,cp=prepare("request-closure",None,original_key,current)
            closure={"binding":cb,"proof":cp,"confirmed":True}
            request("/closure/request",{**closure,"confirmed":False},400,token=current)
            request("/closure/request",{**closure,"ownerId":owners[1]},400,token=current)
            request("/closure/request",closure,401,token=other)
            request("/closure/cancel",{"binding":cb,"proof":cp},401,token=current)
            request("/closure/request",closure,204,token=current)
            pending=closure_status(current)
            require(pending["status"]=="pending" and closure_status(other)["status"]=="none")
            request("/closure/request",closure,401,token=current)
            archive_request("GET","/api/v1/sessions/"+originals[0]["sessionId"],owner,current)
            archive_request("GET","/api/v1/sessions/"+originals[1]["sessionId"],owners[1],other)
            require(list_credentials(current)=={original_key:True})
            db,dp=prepare("request-closure",None,original_key,current)
            duplicate={"binding":db,"proof":dp,"confirmed":True}
            request("/closure/request",duplicate,401,token=current)
            require(closure_status(current)==pending)
            xb,xp=prepare("cancel-closure",None,original_key,current)
            cancel={"binding":xb,"proof":xp}
            request("/closure/cancel",cancel,401,token=other)
            request("/closure/request",{**cancel,"confirmed":True},401,token=current)
            request("/closure/cancel",cancel,204,token=current)
            cancelled=closure_status(current)
            require(cancelled["status"]=="cancelled" and cancelled["requestedAt"]==pending["requestedAt"])
            request("/closure/cancel",cancel,401,token=current)
            request("/closure/request",duplicate,401,token=current)
            require(closure_status(current)==cancelled and closure_status(other)["status"]=="none")
            archive_request("GET","/api/v1/sessions/"+originals[0]["sessionId"],owner,current)
            archive_request("GET","/api/v1/sessions/"+originals[1]["sessionId"],owners[1],other)
            require(list_sessions(current)=={current_ref:own[current_ref]} and list_sessions(other)==foreign)
        binding,proof=prepare("add-credential",None,original_key,current)
        add={"binding":binding,"proof":proof}
        started=request("/add/challenge",add,201,token=current)
        require(started["userHandle"]==first["userHandle"])
        request("/add/challenge",add,401,token=current)
        request("/add/challenge",add,401,token=other)
        credential={"userHandle":first["userHandle"],"id":new_key,"publicKey":"q80","algorithm":-7,"signCount":0,"backupEligible":False,"backupState":False,"verifiedUV":True}
        complete={**add,"challenge":started["challenge"],"credential":credential}
        request("/add/complete",complete,204,token=current)
        request("/add/complete",complete,401,token=current)
        require(list_credentials(current)=={original_key:True,new_key:False})
        login_binding=encoded(os.urandom(32))
        login=request("/auth/challenge",{"binding":login_binding},201)
        lookup={"challenge":login["challenge"],"binding":login_binding,"credentialId":new_key,"userHandle":first["userHandle"]}
        metadata=request("/auth/credential",lookup,200)
        prev={"counter":metadata["signCount"],"backupEligible":False,"backupState":False}
        auth={"challenge":login["challenge"],"binding":login_binding,"assertion":{"credentialId":new_key,"userHandle":first["userHandle"],"previous":prev,"next":{**prev,"counter":1},"verifiedUV":True}}
        issued=request("/auth/complete",auth,201); remember(issued,owner)
        survivor=issued["accessToken"]
        require(list_credentials(survivor)=={original_key:False,new_key:True})
        binding,proof=prepare("remove-credential",original_key,new_key,survivor)
        removal={"binding":binding,"proof":proof,"targetCredentialId":original_key}
        request("/remove",{**removal,"targetCredentialId":new_key},401,token=survivor)
        require(request("/remove",removal,200,token=survivor)=={"revokedSessions":1})
        revoked.append(hashlib.sha256(current.encode()).hexdigest())
        require(list_credentials(survivor)=={new_key:True})
        list_credentials(current,401)
        request("/remove",removal,401,token=survivor)
        archive_request("GET","/api/v1/account",owner,current,selector=False,expected=401)
        binding,proof=prepare("remove-credential",new_key,new_key,survivor)
        request("/remove",{"binding":binding,"proof":proof,"targetCredentialId":new_key},401,token=survivor)
        archive_request("GET","/api/v1/sessions/"+originals[0]["sessionId"],owner,survivor)
        binding,proof=prepare("revoke-all",None,new_key,survivor)
        require(request("/revoke-all",{"binding":binding,"proof":proof},200,token=survivor)=={"revokedSessions":1})
        revoked.append(hashlib.sha256(survivor.encode()).hexdigest())
        request("/revoke-all",{"binding":binding,"proof":proof},401,token=survivor)
        archive_request("GET","/api/v1/account",owner,survivor,selector=False,expected=401)
        list_credentials(survivor,401)
        require(list_credentials(other)=={encoded(bytes([0x30,2])):True})
        archive_request("GET","/api/v1/sessions/"+originals[1]["sessionId"],owners[1],other)
    if "--rate" in sys.argv[1:]:
        require(len(bearers)==6)
        # Remain inside one observed minute; no clock changes or rate resets.
        if time.time()%60>35: time.sleep(61-time.time()%60)
        window=int(time.time()//60)
        bogus_challenge=encoded(os.urandom(32))
        bogus_handle=encoded(os.urandom(32))
        bogus_credential=encoded(os.urandom(32))
        repeated_binding=encoded(os.urandom(32))
        def rejected_lookup(binding,credential,expected):
            value=request("/auth/credential",{"challenge":bogus_challenge,"binding":binding,
                "credentialId":credential,"userHandle":bogus_handle},expected)
            require(value["error"]==("rate_limited" if expected==429 else "unauthenticated"))
            require(value["retryable"]==(expected==429))
        for _ in range(24): rejected_lookup(repeated_binding,bogus_credential,401)
        rejected_lookup(repeated_binding,bogus_credential,429)
        for _ in range(24): rejected_lookup(encoded(os.urandom(32)),bogus_credential,401)
        rejected_lookup(encoded(os.urandom(32)),bogus_credential,429)
        rejected_lookup(encoded(os.urandom(32)),encoded(os.urandom(32)),401)
        # Current remaining owner can still read, then hits its own aggregate
        # active-session budget rather than a credential or binding cap.
        live=tokens[owners[1]][1]
        headers={"Host":fixture["entryHost"],"X-MinimalType-Production-Entry-Key-Id":fixture["entryKeyId"],
            "X-MinimalType-Production-Entry-Key":fixture["entryKey"],"Authorization":"Bearer "+live}
        own_success=0
        for _ in range(101):
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1",entry.port,timeout=7)) as connection:
                connection.request("GET","/internal/v1/prod-entry/sessions",headers=headers)
                response=connection.getresponse(); value=json.loads(response.read())
                require(response.getheader("Cache-Control")=="no-store" and response.status in (200,429))
                if response.status==429:
                    require(value["error"]=="rate_limited" and value["retryable"] is True)
                    negatives+=1
                    break
                require(set(value)=={"sessions"} and len(value["sessions"])==1)
                positives+=1; own_success+=1
        else: raise RuntimeError("owner budget did not refuse")
        require(0<own_success<=100)
        # Unknown subjects cannot cause unbounded key cardinality or bypass
        # the same global cap by rotating a browser binding or credential.
        global_refused=False
        for _ in range(601):
            payload={"challenge":bogus_challenge,"binding":encoded(os.urandom(32)),
                "credentialId":encoded(os.urandom(32)),"userHandle":bogus_handle}
            headers={"Host":fixture["entryHost"],"Content-Type":"application/json",
                "X-MinimalType-Production-Entry-Key-Id":fixture["entryKeyId"],
                "X-MinimalType-Production-Entry-Key":fixture["entryKey"]}
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1",entry.port,timeout=7)) as connection:
                connection.request("POST","/internal/v1/prod-entry/auth/credential",json.dumps(payload,separators=(",",":")),headers)
                response=connection.getresponse(); value=json.loads(response.read())
                require(response.getheader("Cache-Control")=="no-store" and response.status in (401,429))
                negatives+=1
                if response.status==429:
                    require(value["error"]=="rate_limited" and value["retryable"] is True)
                    global_refused=True; break
        require(global_refused and int(time.time()//60)==window)
        rejected_lookup(encoded(os.urandom(32)),encoded(os.urandom(32)),429)
        # Archive lane remains independent even when entry budget exhausted.
        archive_request("GET","/api/v1/sessions/"+originals[1]["sessionId"],owners[1],live)
    if "--preverify" in sys.argv[1:]:
        require("--rate" in sys.argv[1:])
        prebinding=encoded(os.urandom(32)); precredential=encoded(os.urandom(32))
        payload={"binding":prebinding,"credentialId":precredential}
        request("/verify-budget",payload,403,wrong_key=True)
        request("/verify-budget",{**payload,"ownerId":owners[0]},400)
        request("/verify-budget",payload,403,token=live)
        # Dispatch is already exhausted. Independent pre-verification lane
        # can still charge its own canonical requests, no identity mutation.
        for _ in range(12): require(request("/verify-budget",payload,204) is None)
        require(request("/verify-budget",payload,429)["error"]=="rate_limited")
        for _ in range(12):
            require(request("/verify-budget",{**payload,"binding":encoded(os.urandom(32))},204) is None)
        require(request("/verify-budget",{**payload,"binding":encoded(os.urandom(32))},429)["error"]=="rate_limited")
        for _ in range(301):
            subject={"binding":encoded(os.urandom(32)),"credentialId":encoded(os.urandom(32))}
            headers={"Host":fixture["entryHost"],"Content-Type":"application/json",
                "X-MinimalType-Production-Entry-Key-Id":fixture["entryKeyId"],
                "X-MinimalType-Production-Entry-Key":fixture["entryKey"]}
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1",entry.port,timeout=7)) as connection:
                connection.request("POST","/internal/v1/prod-entry/verify-budget",json.dumps(subject,separators=(",",":")),headers)
                response=connection.getresponse(); raw=response.read()
                require(response.getheader("Cache-Control")=="no-store" and response.status in (204,429))
                if response.status==429:
                    value=json.loads(raw)
                    require(value["error"]=="rate_limited" and value["retryable"] is True)
                    negatives+=1; break
                require(not raw); positives+=1
        else: raise RuntimeError("preverification global budget did not refuse")
        require(int(time.time()//60)==window)
        require(request("/verify-budget",{"binding":encoded(os.urandom(32)),"credentialId":encoded(os.urandom(32))},429)["error"]=="rate_limited")
        rejected_lookup(encoded(os.urandom(32)),encoded(os.urandom(32)),429)
        archive_request("GET","/api/v1/sessions/"+originals[1]["sessionId"],owners[1],live)
    kind="production-mock-billing-smoke" if "--billing" in sys.argv[1:] else "production-live-search-closure-preverify-smoke" if "--live" in sys.argv[1:] else "production-search-closure-preverify-smoke" if "--search" in sys.argv[1:] else "production-closure-preverify-smoke" if "--closure" in sys.argv[1:] and "--preverify" in sys.argv[1:] else "production-closure-smoke" if "--closure" in sys.argv[1:] else "production-preverify-smoke" if "--preverify" in sys.argv[1:] else "production-rate-smoke" if "--rate" in sys.argv[1:] else "production-session-management-smoke" if len(bearers)==6 else "production-lifecycle-smoke" if len(bearers)==5 else "production-transport-smoke"
    report = {"kind":kind,"registeredOwners":2,"committedGrants":len(bearers),"positiveChecks":positives,"negativeChecks":negatives,"bearers":bearers,"revokedBearers":revoked,"originals":originals}
    require(private_read(report_path) == b"")
    fd = os.open(report_path, os.O_WRONLY | os.O_TRUNC | os.O_NOFOLLOW)
    with os.fdopen(fd, "wb") as file:
        info = os.fstat(file.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and stat.S_IMODE(info.st_mode) == 0o600)
        file.write(json.dumps(report,separators=(",",":")).encode())


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # Never include arbitrary response/body/secret in diagnostics.
        raise SystemExit("isolated synthetic transport smoke failed")
