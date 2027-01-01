"""Real IPv4-loopback-only internal entry transport acceptance, synthetic.

Never print raw bearer, digest, key, credential or body. No real WebAuthn
signature proof, runtime membership, public endpoint or production network.
"""
import base64
import contextlib
import hashlib
import http.client
import json
import os
import pathlib
import re
import socket
import subprocess
import sys
import time
from jsonschema import Draft202012Validator

PORT, REPLACEMENT_PORT, DEADLINE_MS = map(int, sys.argv[1:4])
OBSERVATION = pathlib.Path(sys.argv[4])
HOST = "minimaltype-prod-entry.invalid"
ROOT = "/internal/v1/prod-entry"
KEY_ID = "X-MinimalType-Production-Entry-Key-Id"
KEY = "X-MinimalType-Production-Entry-Key"
ACTIVE = ("entry-active", "a" * 64)
PREVIOUS = ("entry-previous", "b" * 64)
OWNER = "00000000-0000-4000-8000-000000002201"
CONTRACT = pathlib.Path(__file__).resolve().parents[1] / "contracts" / "internal-production-entry-v1.schema.json"
CONTRACT_BYTES = CONTRACT.read_bytes()
CONTRACT_SHA = hashlib.sha256(CONTRACT_BYTES).hexdigest()
SCHEMA = json.loads(CONTRACT_BYTES)


def require(condition, label):
    if not condition:
        raise AssertionError(label)


def contract_value(schema_ref, value, label):
    validator = Draft202012Validator({"$schema": SCHEMA["$schema"], "$defs": SCHEMA["$defs"], **schema_ref})
    # Never render an invalid instance containing a test token/key/credential.
    require(validator.is_valid(value), label + ": machine-readable DTO mismatch")


def encoded(raw):
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def binding(byte):
    return encoded(bytes([byte]) * 32)


def compact(value):
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False).encode()


def base_headers(key=ACTIVE, host=HOST, content_type="application/json"):
    result = [("Host", host), ("Content-Type", content_type)]
    if key is not None:
        result.extend([(KEY_ID, key[0]), (KEY, key[1])])
    return result


def read_response(peer):
    response = http.client.HTTPResponse(peer)
    response.begin()
    data = response.read(64 * 1024)
    require(len(data) < 64 * 1024, "unbounded response")
    return response.status, {k.lower(): v for k, v in response.getheaders()}, data


def raw_headers(path, headers, method="POST"):
    return (method + " " + path + " HTTP/1.1\r\n" + "".join(k + ": " + v + "\r\n" for k, v in headers) + "Connection: close\r\n\r\n").encode("ascii")


def send(port, path, body=b"{}", *, headers=None, method="POST", framing=True):
    headers = list(base_headers() if headers is None else headers)
    if framing:
        headers.append(("Content-Length", str(len(body))))
    with socket.create_connection(("127.0.0.1", port), timeout=7) as peer:
        peer.settimeout(8)
        peer.sendall(raw_headers(path, headers, method) + body)
        return read_response(peer)


def check_response(result, expected, label):
    status, headers, data = result
    require(status == expected, label + ": unexpected status " + str(status))
    require(headers.get("cache-control") == "no-store", label + ": no-store missing")
    require(headers.get("x-content-type-options") == "nosniff", label + ": nosniff missing")
    require(headers.get("referrer-policy") == "no-referrer", label + ": referrer policy missing")
    require("set-cookie" not in headers and "access-control-allow-origin" not in headers, label + ": browser surface")
    require(headers.get("content-type") == "application/json", label + ": wrong content type")
    value = json.loads(data)
    if expected >= 400:
        require(set(value) == {"error", "requestId", "retryable"}, label + ": unsafe error shape")
        require(re.fullmatch(r"[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}", value["requestId"]) is not None, label + ": request ID")
        require(value["retryable"] == (expected == 503), label + ": retryable mismatch")
        contract_value(SCHEMA["errors"]["body"], value, label)
        require(value["error"] == SCHEMA["errors"][str(expected)], label + ": status/reason contract mismatch")
    return value


def request(route, value, expected, label, *, port=PORT, key=ACTIVE, extra=()):
    path = ROOT + route
    response = check_response(send(port, path, compact(value), headers=base_headers(key) + list(extra)), expected, label)
    if expected < 400:
        route_contract = SCHEMA["routes"][path]
        require(route_contract["method"] == "POST" and route_contract["success"]["status"] == expected, label + ": route contract mismatch")
        contract_value(route_contract["request"], value, label)
        contract_value(route_contract["success"]["body"], response, label)
    return response


def error(route, value, expected, label, **kwargs):
    return request(route, value, expected, label, **kwargs)["error"]


def wire_denial(path, headers, label, *, method="POST", body=b"{}", framing=True):
    # Warp can reject ambiguous wire framing before WAI (or close outright).
    # All actual app JSON errors must retain the shared no-store envelope.
    try:
        result = send(PORT, path, body, headers=headers, method=method, framing=framing)
    except (http.client.RemoteDisconnected, ConnectionResetError, BrokenPipeError):
        return
    require(result[0] in (400, 403, 404, 405), label + ": wire request accepted")
    if result[1].get("content-type") == "application/json":
        check_response(result, result[0], label)


def rotation():
    old = request("/auth/challenge", {"binding": binding(0x61)}, 201, "live previous key", key=PREVIOUS)
    require(set(old) == {"challenge"}, "previous key response shape")
    require(time.time() * 1000 < DEADLINE_MS, "rotation fixture elapsed before replacement check")
    error("/auth/challenge", {"binding": binding(0x62)}, 403, "removed previous key before original expiry", port=REPLACEMENT_PORT, key=PREVIOUS)
    # Observably admit the previous request before expiry: two incomplete
    # bodies occupy both permits, and a third active probe is refused. Then
    # release the active body, and finish the admitted previous body only
    # after its actual UTC expiry. No scheduler-timing false positive.
    delay = DEADLINE_MS / 1000 - 2.8 - time.time()
    if delay > 0:
        time.sleep(delay)
    require(time.time() * 1000 < DEADLINE_MS, "rotation fixture late")
    payload = compact({"binding": binding(0x66)})
    hdrs = base_headers(PREVIOUS) + [("Content-Length", str(len(payload))), ("X-Entry-Lab-Observe", "previous")]
    with contextlib.ExitStack() as stack:
        previous_peer = stack.enter_context(socket.create_connection(("127.0.0.1", PORT), timeout=7))
        active_peer = stack.enter_context(socket.create_connection(("127.0.0.1", PORT), timeout=7))
        previous_peer.settimeout(8)
        active_peer.settimeout(8)
        previous_peer.sendall(raw_headers(ROOT + "/auth/challenge", hdrs) + payload[:1])
        active_peer.sendall(raw_headers(ROOT + "/auth/challenge", base_headers() + [("Content-Length", "2"), ("X-Entry-Lab-Observe", "active")]) + b"{")
        witnesses = {}
        while time.time() * 1000 < DEADLINE_MS - 400:
            witnesses = {}
            for line in OBSERVATION.read_text().splitlines():
                parts = line.split()
                if len(parts) == 2 and parts[0] in ("previous", "active") and parts[1].isdigit():
                    witnesses[parts[0]] = int(parts[1])
            if set(witnesses) == {"previous", "active"}:
                break
            time.sleep(0.01)
        require(set(witnesses) == {"previous", "active"} and all(t < DEADLINE_MS for t in witnesses.values()), "pre-expiry actual body-read witnesses missing")
        check_response(send(PORT, ROOT + "/auth/challenge", b"{}"), 503, "previous and active admitted body permits")
        require(time.time() * 1000 < DEADLINE_MS, "pre-expiry overload proof too late")
        active_peer.sendall(b"}")
        check_response(read_response(active_peer), 400, "release active admitted body")
        time.sleep(max(0, DEADLINE_MS / 1000 + 0.15 - time.time()))
        previous_peer.sendall(payload[1:])
        check_response(read_response(previous_peer), 403, "admitted previous key expires during real body read")
    error("/auth/challenge", {"binding": binding(0x63)}, 403, "expired previous key", key=PREVIOUS)
    error("/auth/challenge", {}, 400, "active key remains admitted")
    print("PASS internal entry active/previous scoped keys, replacement removal before expiry, actual body-crossing absolute expiry")


def boundary():
    payload = {"binding": binding(0x64)}
    for key in [None, ("entry-active", "c" * 64), ("entry-active", "d" * 64), ("unknown", ACTIVE[1]), ("entry-active", "A" * 64)]:
        require(error("/auth/challenge", payload, 403, "wrong or missing scoped key", key=key) == "forbidden", "nonuniform key refusal")
    for name in [
        "Cookie", "Origin", "Referer", "Sec-Fetch-Site", "Sec-Fetch-User", "Authorization",
        "Proxy-Authorization", "Forwarded", "X-Forwarded-For", "X-Forwarded-Arbitrary", "X-Real-IP",
        "X-Expected-Account", "X-MinimalType-Alpha-Key", "X-MinimalType-Archive-Key", "X-MinimalType-Bearer-Key", "X-MinimalType-Production-Archive-Key",
    ]:
        error("/auth/challenge", payload, 403, "forbidden browser/proxy/scope header", extra=[(name, "synthetic")])
    check_response(send(PORT, ROOT + "/auth/challenge", compact(payload), headers=base_headers(host=HOST + ":443")), 403, "wrong host")
    for header in [("Host", HOST), (KEY_ID, ACTIVE[0]), (KEY, ACTIVE[1]), ("Content-Type", "application/json")]:
        wire_denial(ROOT + "/auth/challenge", base_headers() + [header], "duplicate host/key/ID/content type", body=compact(payload))
    framing_payload = compact({"binding": binding(0x67)})
    size = str(len(framing_payload))
    wire_denial(ROOT + "/auth/challenge", base_headers() + [("Content-Length", size), ("Content-Length", size)], "duplicate length with valid DTO", body=framing_payload, framing=False)
    framed = (hex(len(framing_payload))[2:] + "\r\n").encode() + framing_payload + b"\r\n0\r\n\r\n"
    wire_denial(ROOT + "/auth/challenge", base_headers() + [("Content-Length", size), ("Transfer-Encoding", "chunked")], "ambiguous framing with valid DTO", body=framed, framing=False)
    check_response(send(PORT, ROOT + "/auth/challenge?owner=synthetic", compact(payload)), 400, "query forbidden")
    check_response(send(PORT, ROOT + "/auth/challenge", b"", method="GET"), 405, "POST only")
    for path in [ROOT + "/auth/challenge/", ROOT + "/%61uth/challenge", ROOT + "/auth/./challenge", "/api/v1/sessions", "/api/v1/alpha/credentials"]:
        check_response(send(PORT, path, compact(payload)), 404, "closed raw routes and archive/Alpha separation")
    check_response(send(PORT, ROOT + "/auth/challenge", compact(payload), headers=base_headers(content_type="application/json; charset=utf-8")), 400, "exact content type")
    for raw in [
        b"{}", compact({"binding": binding(0x64), "ownerId": OWNER}),
        compact({"binding": binding(0x64), "challenge": binding(1)}),
        b'{"binding":"' + binding(0x64).encode() + b'","binding":"' + binding(0x64).encode() + b'"}',
        compact({"binding": "A" * 42 + "B"}), compact({"binding": binding(0x64) + "="}),
        compact({"binding": [binding(0x64)]}), b'{"binding":"\xff"}', compact(payload) + b"{}",
    ]:
        check_response(send(PORT, ROOT + "/auth/challenge", raw), 400, "closed canonical DTO")
    print("PASS exact internal authority/route/method/framing/header boundary, duplicate-safe canonical DTO, no archive/Alpha/browser surface")


def independent_committed(grant):
    require(set(grant) == {"accountId", "accessToken", "expiresAt"}, "grant response shape")
    require(grant["accountId"] == OWNER, "wrong grant owner")
    token = grant["accessToken"]
    require(re.fullmatch(r"[A-Za-z0-9_-]{64}", token) is not None, "invalid generated bearer")
    require(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z", grant["expiresAt"]) is not None, "invalid expiry")
    digest = hashlib.sha256(token.encode()).hexdigest()
    # Actual separate narrow bearer PostgreSQL role only; never send raw
    # bearer to psql or stdout. Explicit loopback/marker and no DATABASE_URL.
    env = dict(os.environ, LD_LIBRARY_PATH="/tmp/mt-toolchain/usr/lib/x86_64-linux-gnu")
    command = ["/tmp/mt-toolchain/usr/lib/postgresql/17/bin/psql", "-X", "-h", "127.0.0.1", "-p", "58717", "-d", "mt_genesis_lab", "-U", "mt_context_prod_bearer", "-qAt", "-v", "ON_ERROR_STOP=1", "-v", "digest=" + digest]
    sql = """DO $$ BEGIN
      IF current_user<>'mt_context_prod_bearer' OR current_database()<>'mt_genesis_lab'
         OR host(inet_server_addr()) IS DISTINCT FROM '127.0.0.1'
         OR (SELECT count(*) FROM public.prod_context_lab_marker WHERE marker='GENESIS_SYNTHETIC_TYPED_CONTEXT_ONLY')<>1
      THEN RAISE EXCEPTION 'not isolated entry bearer lookup'; END IF;
    END $$;
    SELECT account_id::text || '|' || to_char(session_expires_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
    FROM genesis.prod_authenticate_session(decode(:'digest','hex'));"""
    checked = subprocess.run(command, input=sql, text=True, capture_output=True, env=env, timeout=5)
    require(checked.returncode == 0 and checked.stdout.strip() == OWNER + "|" + grant["expiresAt"], "independent committed bearer digest lookup and exact expiry")
    return digest


def state(counter, eligible=False, bs=False):
    return {"counter": counter, "backupEligible": eligible, "backupState": bs}


def transaction_paths():
    bind = binding(0x70)
    initial_request = {"grant": "L" * 64, "binding": bind}
    require(error("/onboard/challenge", {"grant": "Z" * 64, "binding": bind}, 401, "unknown grant") == "unauthenticated", "nonuniform denial")
    initial = request("/onboard/challenge", initial_request, 201, "initial challenge")
    require(set(initial) == {"challenge", "userHandle"} and initial["userHandle"] == binding(0x44), "initial response shape/handle")
    require(re.fullmatch(r"[A-Za-z0-9_-]{43}", initial["challenge"]) is not None, "initial canonical challenge")
    credential = {"userHandle": initial["userHandle"], "id": encoded(bytes([0x22, 1])), "publicKey": "q80", "algorithm": -7, "signCount": 0, "backupEligible": False, "backupState": False, "verifiedUV": True}
    registration = {**initial_request, "challenge": initial["challenge"], "credential": credential}
    for bad in [
        {**registration, "ownerId": OWNER}, {**registration, "sessionDigest": "0" * 64},
        {**registration, "credential": {**credential, "verifiedUV": False}},
        {**registration, "credential": {**credential, "signCount": 0.5}},
        {**registration, "credential": {**credential, "signCount": 4294967296}},
        {**registration, "credential": {**credential, "algorithm": -8}},
        {**registration, "credential": {**credential, "extra": True}},
        {**registration, "credential": {**credential, "backupState": True}},
    ]:
        error("/onboard/complete", bad, 400, "strict nested registration")
    duplicate = compact(registration).replace(b'"verifiedUV":true', b'"verifiedUV":true,"verifiedUV":true')
    check_response(send(PORT, ROOT + "/onboard/complete", duplicate), 400, "nested duplicate registration")
    error("/onboard/complete", {**registration, "binding": binding(0x71)}, 401, "wrong registration binding")
    first = request("/onboard/complete", registration, 201, "committed registration")
    first_digest = independent_committed(first)
    error("/onboard/complete", registration, 401, "registration replay")
    login = request("/auth/challenge", {"binding": bind}, 201, "anonymous challenge")
    require(set(login) == {"challenge"} and login["challenge"] != initial["challenge"], "anonymous generated challenge response")
    lookup = {"challenge": login["challenge"], "binding": bind, "credentialId": credential["id"], "userHandle": initial["userHandle"]}
    expected_meta = {"publicKey": "q80", "algorithm": -7, "signCount": 0, "backupEligible": False, "backupState": False}
    require(request("/auth/credential", lookup, 200, "exact trusted verifier metadata") == expected_meta, "unexpected verifier metadata")
    for bad in [{**lookup, "binding": binding(0x71)}, {**lookup, "userHandle": binding(0x55)}, {**lookup, "credentialId": "Ag"}]:
        require(error("/auth/credential", bad, 401, "undiscoverable credential") == "unauthenticated", "nonuniform verifier denial")
    require(request("/auth/credential", lookup, 200, "metadata donor still live") == expected_meta, "metadata lost")
    assertion = {"credentialId": credential["id"], "userHandle": initial["userHandle"], "previous": state(0), "next": state(1), "verifiedUV": True}
    completion = {"challenge": login["challenge"], "binding": bind, "assertion": assertion}
    for bad in [
        {**completion, "tokenHash": "0" * 64},
        {**completion, "accessToken": "A" * 64},
        {**completion, "assertion": {**assertion, "verifiedUV": False}},
        {**completion, "assertion": {**assertion, "previous": {**state(0), "ownerId": OWNER}}},
        {**completion, "assertion": {**assertion, "next": state(1, True, False)}},
        {**completion, "assertion": {**assertion, "next": state(2.5)}},
        {**completion, "assertion": {**assertion, "next": {**state(1), "nested": {"extra": True}}}},
    ]:
        error("/auth/complete", bad, 400, "strict nested assertion")
    duplicate = compact(completion).replace(b'"counter":0', b'"counter":0,"counter":0')
    check_response(send(PORT, ROOT + "/auth/complete", duplicate), 400, "nested duplicate prior counter")
    duplicate_next = compact(completion).replace(b'"counter":1', b'"counter":1,"counter":1')
    check_response(send(PORT, ROOT + "/auth/complete", duplicate_next), 400, "nested duplicate next counter")
    error("/auth/complete", {**completion, "assertion": {**assertion, "previous": state(1), "next": state(2)}}, 401, "stale prior counter")
    second = request("/auth/complete", completion, 201, "committed authentication")
    require(first_digest != independent_committed(second), "bearer reused")
    error("/auth/complete", completion, 401, "authentication replay")
    # Actual SQL fault after session insert must be sanitized 503 and grant
    # absent, with independent Haskell admin state verified after test.
    faulty_request = {"grant": "M" * 64, "binding": binding(0x72)}
    faulty_initial = request("/onboard/challenge", faulty_request, 201, "fault fixture challenge")
    faulty_credential = {**credential, "userHandle": faulty_initial["userHandle"], "id": encoded(bytes([0x22, 2]))}
    require(error("/onboard/complete", {**faulty_request, "challenge": faulty_initial["challenge"], "credential": faulty_credential}, 503, "actual marker fault") == "temporarily_unavailable", "unsafe storage fault envelope")
    print("PASS all five actual entry POST routes, exact metadata/committed independent digest, duplicate/canonical/UV/CAS/replay/fault denials")


def resource_bounds():
    oversized = b"x" * (16 * 1024 + 1)
    check_response(send(PORT, ROOT + "/auth/challenge", oversized), 413, "known oversized body")
    chunked = (hex(len(oversized))[2:] + "\r\n").encode() + oversized + b"\r\n0\r\n\r\n"
    check_response(send(PORT, ROOT + "/auth/challenge", chunked, headers=base_headers() + [("Transfer-Encoding", "chunked")], framing=False), 413, "chunked oversized body")
    payload = compact({"binding": binding(0x73)})
    hdrs = base_headers() + [("Content-Length", str(len(payload)))]
    with contextlib.ExitStack() as stack:
        peers = []
        for _ in range(2):
            peer = stack.enter_context(socket.create_connection(("127.0.0.1", PORT), timeout=7))
            peer.settimeout(8)
            peer.sendall(raw_headers(ROOT + "/auth/challenge", hdrs) + payload[:1])
            peers.append(peer)
        # Actual body admission: wait for observed refusal, not fixed sleep
        # as substitute for assertion. Probe invalid DTO has no mutation.
        until = time.monotonic() + 2.5
        observed = False
        while time.monotonic() < until:
            reply = send(PORT, ROOT + "/auth/challenge", b"{}")
            if reply[0] == 503:
                check_response(reply, 503, "bounded entry lane overload")
                observed = True
                break
            check_response(reply, 400, "probe during admission")
            time.sleep(0.02)
        require(observed, "entry admission did not refuse while two bodies stalled")
        for peer in peers:
            check_response(read_response(peer), 503, "incomplete body actual deadline")
    error("/auth/challenge", {}, 400, "entry capacity restored after body timeouts")
    print("PASS known/chunked oversized body refused, actual incomplete body deadlines and bounded entry admission/permit recovery")


if __name__ == "__main__":
    require(CONTRACT.with_name("internal-production-entry-v1.sha256").read_text() == CONTRACT_SHA + "  " + CONTRACT.name + "\n", "entry contract SHA mismatch")
    Draft202012Validator.check_schema(SCHEMA)
    require(len(SCHEMA["routes"]) == 5, "unexpected entry route count")
    for schema_name, invalid in [("CredentialId", "IQE\n"), ("PublicKeyCose", "q80\n"), ("KeyId", "entry-active\n"), ("AccountId", OWNER + "\n"), ("Expiry", "2027-01-01T00:00:00.000Z\n")]:
        validator = Draft202012Validator({"$schema": SCHEMA["$schema"], "$defs": SCHEMA["$defs"], "$ref": "#/$defs/" + schema_name})
        require(not validator.is_valid(invalid), "machine schema trailing newline parity")
    rotation()
    boundary()
    transaction_paths()
    resource_bounds()
    print("PASS actual internal HTTP positive DTO/error responses validated against exact machine-readable contract SHA256 " + CONTRACT_SHA)
