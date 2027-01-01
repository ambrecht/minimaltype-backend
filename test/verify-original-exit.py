"""Independent Python verifier of actual serialized ORIGINAL-EXIT v2 pages.

Reads only a private marked synthetic test file, one bounded page and one
legal original at a time. Never prints original bytes, token or identifier.
Fixture expected bytes, SHA/UTF-16, canonical manifest chain and HMAC claims
are independently implemented here, not imported from the Haskell producer.
"""
import base64
import hashlib
import hmac
import json
from pathlib import Path
import re
import sys
import time
import uuid

from jsonschema import Draft202012Validator

PAGE_LIMIT = 512*1024
RAW_LIMIT = 256*1024
MAX_ORIGINAL = 6_000_000
KEY = bytes([91])*32  # explicitly synthetic test key, never production
PAGE_FIELDS = {"schemaVersion", "accountId", "epoch", "highWater", "maximumOriginalSequence", "totalOriginals", "completedOriginals", "chainSha256", "fragments", "nextPage", "completion"}
FRAGMENT_FIELDS = {"sessionId", "archiveSequence", "schemaVersion", "byteLength", "utf16Units", "textSha256", "startedAt", "completedAt", "archivedAt", "offset", "bytesBase64Url", "fragmentSha256"}
DESCRIPTOR_FIELDS = FRAGMENT_FIELDS-{"offset", "bytesBase64Url", "fragmentSha256"}
UTC = re.compile(r"(?:[0-9]{4}|\+(?!00[0-9]{4})[0-9]{6}|-(?!000000)[0-9]{6})-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{6}Z\Z")
HEX = re.compile(r"[0-9a-f]{64}\Z")
DECIMAL = re.compile(r"(?:0|[1-9][0-9]*)\Z")
B64 = re.compile(r"[A-Za-z0-9_-]+\Z")


def require(condition, reason):
    if not condition:
        raise AssertionError(reason)


def digest(raw):
    return hashlib.sha256(raw).digest()


def framed(fields):
    return b"\x00".join(str(value).encode("ascii") for value in fields)


def canonical_uuid(value):
    require(isinstance(value, str) and str(uuid.UUID(value)) == value, "noncanonical UUID")
    return value


def decimal(value):
    require(isinstance(value, str) and DECIMAL.fullmatch(value) and int(value) <= 2**63-1, "noncanonical sequence/count")
    return int(value)


def canonical_b64(value):
    require(isinstance(value, str) and B64.fullmatch(value), "noncanonical base64url")
    decoded = base64.urlsafe_b64decode(value+"="*((-len(value))%4))
    require(base64.urlsafe_b64encode(decoded).decode().rstrip("=") == value, "noncanonical base64url tail bits")
    return decoded


def b64(raw):
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def leaf(header):
    return digest(b"minimaltype.export.original-record.v2\0"+framed([
        header["sessionId"], header["archiveSequence"], header["schemaVersion"], header["byteLength"],
        header["utf16Units"], header["textSha256"], header["startedAt"] or "-", header["completedAt"], header["archivedAt"]]))


def seed(owner, epoch, highwater, count, maximum):
    return digest(b"minimaltype.export.original-manifest.v2\0"+framed([owner, epoch, highwater, count, maximum]))


def step(previous, header):
    return digest(b"minimaltype.export.original-chain.v2\0"+previous+leaf(header))


def fixture(index, kind):
    if kind == "expanded-time":
        require(index in (0,1), "extra expanded timestamp original")
        if index == 0:
            return 490020, 1, "expanded time one", "-000001-01-02T03:04:05.123456Z", "0000-01-02T03:04:05.123456Z", "+010000-01-02T03:04:05.123456Z"
        return 490021, 4, "expanded time two", None, "+294276-01-02T03:04:05.123456Z", "+294276-01-03T03:04:05.654321Z"
    if index == 0:
        return 400000, 1, "\u0800"*2_000_000, None, "2026-12-29T13:24:00.123000Z", "2026-12-29T13:25:00.654321Z"
    if 1 <= index <= 50105:
        return 400000+index, 2*index+1, f"Original-{index} — e\u0301 文字 😀\r\n\x00", "2026-12-29T13:23:00.111000Z" if index%2 == 0 else None, "2026-12-29T13:24:00.123000Z", "2026-12-29T13:25:00.654321Z"
    require(index == 50106, "unexpected extra retained original")
    return 499999, 100215, "appended after frozen exit", None, "2026-12-29T13:24:00.000000Z", None


def validate_complete_original(header, raw, index, kind):
    identifier, sequence, text, started, completed, archived = fixture(index, kind)
    expected=text.encode("utf-8")
    require(header["sessionId"] == f"00000000-0000-4000-8000-{identifier:012d}" and decimal(header["archiveSequence"]) == sequence, "original missing, repeated or out of order")
    require(bytes(raw) == expected and header["byteLength"] == len(expected) and header["textSha256"] == digest(expected).hex(), "independent exact original byte/hash mismatch")
    decoded=bytes(raw).decode("utf-8", "strict")
    require(decoded == text and header["utf16Units"] == len(decoded.encode("utf-16-le"))//2, "strict Unicode/code-unit mismatch")
    require(header["startedAt"] == started and header["completedAt"] == completed and (archived is None or header["archivedAt"] == archived), "immutable timestamp mismatch")


def verify_token(token, complete, page, last, partial, offset, chain, fixed_expiry):
    require(isinstance(token, str) and len(token) <= 2048, "invalid export receipt/continuation")
    version, payload_text, signature_text = token.split(".")
    require(version == ("oc2" if complete else "oe2"), "wrong export token purpose")
    payload=canonical_b64(payload_text)
    signature=canonical_b64(signature_text)
    purpose=b"minimaltype.export.original.complete.v2\0" if complete else b"minimaltype.export.original.page.v2\0"
    require(len(signature)==32 and hmac.compare_digest(signature,hmac.new(KEY,purpose+payload,hashlib.sha256).digest()), "independent HMAC verification failed")
    fields=payload.decode("ascii").split("|")
    require(len(fields)==12, "invalid export token field count")
    expected=[page["accountId"],page["epoch"],page["highWater"],page["maximumOriginalSequence"],page["totalOriginals"],page["completedOriginals"],str(last)]
    expected+=([partial["archiveSequence"],str(offset),b64(leaf(partial))] if partial is not None else ["-","-","-"])
    expected+=[b64(chain)]
    expires=decimal(fields[-1])
    require(fields[:-1]==expected and expires>int(time.time()), "signed export progress/expiry mismatch")
    require(fixed_expiry is None or expires==fixed_expiry, "export expiry silently renewed")
    return expires


def verify(path, kind):
    require(kind in ("frozen","fresh","expanded-time"), "invalid synthetic export kind")
    if kind == "expanded-time":
        wanted,highwater,maximum,owner=2,5,4,"00000000-0000-4000-8000-000000300006"
    else:
        wanted=50106 if kind=="frozen" else 50107
        highwater=100214 if kind=="frozen" else 100215
        maximum=100211 if kind=="frozen" else 100215
        owner="00000000-0000-4000-8000-000000300001"
    identity=None
    chain=None
    current=None
    raw=bytearray()
    count=0
    last=0
    pages=0
    total_bytes=0
    complete=False
    expiry=None
    schema=json.loads((Path(__file__).resolve().parents[1]/"contracts"/"internal-original-exit-v2.schema.json").read_text())
    Draft202012Validator.check_schema(schema)
    validator=Draft202012Validator(schema)
    with Path(path).open("rb") as stream:
        while True:
            line=stream.readline(PAGE_LIMIT+2)
            if not line:
                break
            require(not complete and line.endswith(b"\n") and len(line)-1<=PAGE_LIMIT, "extra page or encoded bound violation")
            pages+=1
            page=json.loads(line)
            require(validator.is_valid(page), "actual original exit page violated structural schema")
            require(set(page)==PAGE_FIELDS and page["schemaVersion"]==2 and page["accountId"]==owner, "invalid original-only page contract")
            canonical_uuid(page["accountId"])
            canonical_uuid(page["epoch"])
            require(decimal(page["highWater"])==highwater and decimal(page["maximumOriginalSequence"])==maximum and decimal(page["totalOriginals"])==wanted, "frozen window identity/count mismatch")
            ident=(page["accountId"],page["epoch"],page["highWater"],page["maximumOriginalSequence"],page["totalOriginals"])
            if identity is None:
                identity=ident
                chain=seed(owner,page["epoch"],highwater,wanted,maximum)
            require(identity==ident, "export changed identity across pages")
            require(isinstance(page["fragments"],list) and 1<=len(page["fragments"])<=100, "invalid bounded fragment list")
            page_raw=0
            for fragment in page["fragments"]:
                require(set(fragment)==FRAGMENT_FIELDS, "unexpected original descriptor field (mutable state must not leak)")
                header={k:fragment[k] for k in DESCRIPTOR_FIELDS}
                canonical_uuid(header["sessionId"])
                sequence=decimal(header["archiveSequence"])
                require(last<sequence<=maximum and header["schemaVersion"]==1 and type(header["byteLength"]) is int and 1<=header["byteLength"]<=MAX_ORIGINAL and type(header["utf16Units"]) is int and 1<=header["utf16Units"]<=2_000_000 and HEX.fullmatch(header["textSha256"]), "invalid immutable descriptor bounds")
                require((header["startedAt"] is None or UTC.fullmatch(header["startedAt"])) and UTC.fullmatch(header["completedAt"]) and UTC.fullmatch(header["archivedAt"]), "noncanonical microsecond UTC timestamp")
                if current is None:
                    current=header
                    raw=bytearray()
                require(current==header and type(fragment["offset"]) is int and fragment["offset"]==len(raw), "fragment descriptor/offset changed or gap/overlap")
                chunk=canonical_b64(fragment["bytesBase64Url"])
                require(1<=len(chunk)<=RAW_LIMIT and digest(chunk).hex()==fragment["fragmentSha256"], "fragment hash or bound mismatch")
                page_raw+=len(chunk)
                total_bytes+=len(chunk)
                raw.extend(chunk)
                require(len(raw)<=header["byteLength"], "fragment overflow")
                if len(raw)==header["byteLength"]:
                    validate_complete_original(current,raw,count,kind)
                    chain=step(chain,current)
                    last=sequence
                    count+=1
                    current=None
                    raw=bytearray()
            require(page_raw<=RAW_LIMIT and decimal(page["completedOriginals"])==count and page["chainSha256"]==chain.hex(), "page byte or independent rolling manifest mismatch")
            if page["completion"] is not None:
                require(page["nextPage"] is None and current is None and count==wanted and last==maximum, "premature export completion")
                expiry=verify_token(page["completion"],True,page,last,current,len(raw),chain,expiry)
                complete=True
            else:
                require(page["nextPage"] is not None and count<wanted, "missing continuation")
                expiry=verify_token(page["nextPage"],False,page,last,current,len(raw),chain,expiry)
    require(complete and count==wanted and last==maximum and current is None, "missing final signed completion or original")
    print(f"PASS independent original exit {kind}: {count} originals, {pages} pages, {total_bytes} exact bytes, strict UTF8/UTF16, all fragment/original hashes, rolling manifest and signed completion")


if __name__ == "__main__":
    verify(sys.argv[1],sys.argv[2])
