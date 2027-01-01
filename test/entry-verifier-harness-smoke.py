"""Trusted synthetic harness smoke only, NOT WebAuthn verification.

Exercise the exact descriptor/driver interface and all five entry endpoints
for two independent preauthorized owners. No raw bearer/key/grant logs.
"""
import base64
import hashlib
import http.client
import json
import os
import pathlib
import re
import stat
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
    require(set(fixture) == {"kind","backendCommit","contractSha256","contractPath","entryUrl","entryHost","entryKeyId","entryKey","syntheticBrowserRpId","fixtures"})
    require(fixture["kind"] == "synthetic-entry-verifier-harness-v1" and fixture["entryHost"] == "minimaltype-prod-entry.invalid")
    require(fixture["syntheticBrowserRpId"] == "localhost" and re.fullmatch(r"[a-f0-9]{40}",fixture["backendCommit"]) is not None)
    require(hashlib.sha256(pathlib.Path(fixture["contractPath"]).read_bytes()).hexdigest() == fixture["contractSha256"])
    entry = urlsplit(fixture["entryUrl"])
    require(entry.scheme == "http" and entry.hostname == "127.0.0.1" and entry.port is not None and not entry.path and not entry.query and not entry.fragment and not entry.username)
    require(len(fixture["fixtures"]) == 2 and len({f["ownerId"] for f in fixture["fixtures"]}) == 2)

    positives = 0
    negatives = 0
    bearers = []

    def request(path, payload, expected, wrong_key=False):
        nonlocal positives, negatives
        headers = {"Host": fixture["entryHost"], "Content-Type": "application/json",
                   "X-MinimalType-Production-Entry-Key-Id": fixture["entryKeyId"],
                   "X-MinimalType-Production-Entry-Key": "f" * 64 if wrong_key else fixture["entryKey"]}
        # No redirect or arbitrary destination, no browser/forwarded headers.
        con = http.client.HTTPConnection("127.0.0.1", entry.port, timeout=7)
        try:
            con.request("POST", "/internal/v1/prod-entry" + path, json.dumps(payload,separators=(",",":")), headers)
            response = con.getresponse()
            require(response.status == expected and response.getheader("Cache-Control") == "no-store")
            value = json.loads(response.read(16384))
            require(not response.getheader("Set-Cookie") and not response.getheader("Access-Control-Allow-Origin"))
        finally:
            con.close()
        if expected < 400:
            positives += 1
        else:
            negatives += 1
            require(set(value) == {"error","requestId","retryable"})
        return value

    def remember(value, owner):
        require(set(value) == {"accountId","accessToken","expiresAt"} and value["accountId"] == owner)
        raw = value["accessToken"]
        require(re.fullmatch(r"[A-Za-z0-9_-]{64}",raw) is not None)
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
    report = {"kind":"transport-smoke","registeredOwners":2,"committedGrants":4,"positiveChecks":positives,"negativeChecks":negatives,"bearers":bearers}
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
