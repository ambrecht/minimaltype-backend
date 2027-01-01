"""Independent streaming byte/manifest/category verification of guarded lab artifacts."""
import base64
import collections
import hashlib
import json
import pathlib
import sys


def require(condition):
    if not condition:
        raise RuntimeError("synthetic complete account export mismatch")


def sid(number):
    return f"00000000-0000-4000-8000-{number:012d}"


def expected_text(identifier, kind):
    number = int(identifier[-12:])
    if kind == "large":
        if number == 400000:
            return ("\u0800" * 2_000_000).encode()
        if 400001 <= number <= 450105:
            return f"Original-{number-400000} — e\u0301 文字 😀\r\n\x00".encode()
        if number == 499999:
            return b"appended after frozen exit"
    else:
        if number == 490010:
            return b"a"*4300
        if number == 490011:
            return b"b"*4300
        if number == 490012 and kind == "fresh":
            return b"after account snapshot"
    raise RuntimeError("unexpected synthetic original")


def verify(path, kind):
    require(kind in ("large","frozen","fresh"))
    owner = sid(300001 if kind == "large" else 300002)
    expected_count = 50107 if kind == "large" else (2 if kind == "frozen" else 3)
    counts = collections.Counter()
    manifest = hashlib.sha256()
    preceding = 0
    original_ids = set()
    states = set()
    receipts = set()
    changes = set()
    revisions = {}
    links = []
    pending = None
    footer = None
    def pairs(items):
        result = dict(items)
        require(len(result)==len(items))
        return result
    def flush(current):
        if current is None: return
        identifier,descriptor,raw=current
        require(len(raw)==int(descriptor["byteLength"]) and hashlib.sha256(raw).hexdigest()==descriptor["textSha256"])
        require(len(raw.decode("utf8").encode("utf-16-le"))//2==descriptor["utf16Units"])
        if descriptor["type"]=="originalFragment":
            require(identifier not in original_ids and bytes(raw)==expected_text(identifier,kind))
            original_ids.add(identifier)
        else:
            require(kind=="fresh" and identifier not in revisions)
            expected=("Refine — é 文字 😀\x00".encode() if identifier==sid(491001) else b"")
            require(identifier in (sid(491001),sid(491002)) and bytes(raw)==expected)
            require(descriptor["parentRevisionId"]==(None if identifier==sid(491001) else sid(491001)))
            require(descriptor["sessionId"]==sid(490010))
            revisions[identifier]=descriptor["parentRevisionId"]
    with open(path,"rb") as file:
        for index,line in enumerate(file):
            require(line.endswith(b"\n") and len(line)<1024*1024 and footer is None)
            row=json.loads(line,object_pairs_hook=pairs)
            category=row["type"]
            if category=="completion":
                flush(pending);pending=None;footer=row
                require(set(row)=={"type","schemaVersion","accountId","epoch","highWater","recordCount","precedingBytes","counts","sha256"})
                require(row["accountId"]==owner and row["epoch"]==header["epoch"] and row["highWater"]==header["highWater"])
                require(int(row["recordCount"])==index and int(row["precedingBytes"])==preceding and row["counts"]==dict(counts) and row["sha256"]==manifest.hexdigest())
                continue
            manifest.update(line);preceding+=len(line);counts[category]+=1
            if index==0:
                header=row
                require(set(row)=={"type","schemaVersion","accountId","epoch","highWater","timestampEncoding"} and category=="header" and row["accountId"]==owner and row["timestampEncoding"]=="UTC-microseconds-with-era")
                require(int(row["highWater"])==(100215 if kind=="large" else (2 if kind=="frozen" else 3)))
                continue
            if category in ("originalFragment","refineFragment"):
                identifier=row["sessionId"] if category=="originalFragment" else row["revisionId"]
                descriptor={k:v for k,v in row.items() if k not in ("offset","bytesBase64Url","fragmentSha256")}
                if pending is None or pending[0]!=identifier:
                    flush(pending);pending=(identifier,descriptor,bytearray())
                _,previous,raw=pending
                require(previous==descriptor and len(raw)==int(row["offset"]))
                raw_chunk=base64.urlsafe_b64decode(row["bytesBase64Url"]+"="*((-len(row["bytesBase64Url"]))%4))
                require(base64.urlsafe_b64encode(raw_chunk).decode().rstrip("=")==row["bytesBase64Url"] and len(raw_chunk)<=131072 and hashlib.sha256(raw_chunk).hexdigest()==row["fragmentSha256"])
                raw.extend(raw_chunk)
                if len(raw)==int(descriptor["byteLength"]):
                    flush(pending);pending=None
                continue
            require(pending is None)
            if category=="account":
                require(set(row)=={"type","accountId","state","createdAt","epoch","highWater"} and row["accountId"]==owner and row["epoch"]==header["epoch"])
            elif category=="entitlement":
                require(set(row)=={"type","entitlement","validUntil"} and row["entitlement"]=="cloud_sync")
            elif category=="sessionState":
                require(set(row)=={"type","sessionId","revision","trashedAt","title","tags","status","metadataVersion","extensions"})
                identifier=row["sessionId"];require(identifier not in states);states.add(identifier)
                if kind=="fresh" and identifier==sid(490010):
                    require(row["title"]=="after-account-snapshot" and row["revision"]=="2" and row["extensions"]=={"fixture":True})
                elif kind=="frozen":
                    require(row["title"] is None and row["revision"]=="1")
                elif kind=="large" and identifier!=sid(499999):
                    require(row["title"]=="mutable-title" and row["tags"]==["synthetic"])
            elif category=="receipt":
                require(set(row)=={"type","operationId","sessionId","kind","changeSequence","committedAt","textSha256","originalRevision","result","schemaVersion","completedAt"})
                identifier=row["sessionId"];require(identifier not in receipts and hashlib.sha256(expected_text(identifier,kind)).hexdigest()==row["textSha256"]);receipts.add(identifier)
            elif category=="change":
                require(set(row)=={"type","sequence","kind","sessionId","revisionId","resourceRevision","createdAt"})
                identifier=row["sessionId"];require(identifier not in changes);changes.add(identifier)
            elif category=="sessionLink":
                require(kind=="fresh" and row=={"type":"sessionLink","sourceId":sid(490010),"targetId":sid(490011),"kind":"reflection"});links.append(row)
            else:
                raise RuntimeError("unexpected synthetic account export category")
    require(footer is not None and counts["header"]==counts["account"]==counts["entitlement"]==1 and len(original_ids)==expected_count and states==original_ids)
    if kind=="large":
        require(receipts==changes=={sid(499999)} and not revisions and not links)
    else:
        require(receipts==changes==original_ids)
        require((len(revisions),len(links))==((2,1) if kind=="fresh" else (0,0)))
    require(pathlib.Path(path).stat().st_size<=64*1024*1024)
    print(f"PASS independent full account artifact {kind}: {len(original_ids)} originals, {len(states)} states, {len(revisions)} revisions, {len(links)} links, {sum(counts.values())} exact records, {preceding} hashed bytes")


if __name__=="__main__":
    try: verify(sys.argv[1],sys.argv[2])
    except Exception: raise SystemExit("synthetic complete account export rejected")
