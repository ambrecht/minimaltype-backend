"""Bounded real loopback HTTP workload for 100 marked synthetic production authors.

No production service, token/text/cursor logging, hidden retry, or SLA claim.
Latency measures preconnected request send through full HTTP response body;
connection setup and validation are deliberately separate. Only aggregate
metrics and private synthetic retry indices leave the workload driver.
"""
from concurrent.futures import ThreadPoolExecutor
import contextlib
import hashlib
import http.client
import json
import math
from pathlib import Path
import platform
import re
import sys
import threading
import time

from http_support import error, require
from wire_contract import audit_exchange

PORT = int(sys.argv[1])
MODE = sys.argv[2]
HOST = "minimaltype-prod-archive.invalid"
KEY_ID = "X-MinimalType-Production-Archive-Key-Id"
KEY = "X-MinimalType-Production-Archive-Key"
BASE = "/api/v1"
READY = "/internal/v1/prod-archive/ready"
LEVELS = [1, 4, 10, 25, 50, 100]
OPS = ("archive", "read", "sync")
COMPARE_OPS = ("account", "read")


def owner(n):
    require(1 <= n <= 100, "invalid synthetic workload owner")
    return f"00000000-0000-4000-8000-{200000+n:012d}"


def token(n, lane="initial"):
    owner(n)
    # Exact independent synthetic fixture-issued bearer, never logged.
    return hashlib.sha256(f"typed-tenant-020-{lane}-{n}".encode()).hexdigest()


def auth(n=None, lane="initial", expected=True):
    hdr = {"Host": HOST, KEY_ID: "archive-lab", KEY: "c" * 64}
    if n is not None:
        hdr["Authorization"] = "Bearer " + token(n, lane)
        if expected:
            hdr["X-Expected-Account"] = owner(n)
    return hdr


def size(n):
    return 262144 if n % 25 == 0 else (16384 if n % 5 == 0 else 1024)


def text_for(n, stage, target):
    prefix = f"Synthetic concurrent HTTP author {n} stage {stage} — e\u0301 文字 😀\r\n\x00"
    return prefix + "x" * (target - len(prefix.encode()))


def payload(n, stage):
    require(1 <= stage <= 6, "invalid synthetic workload stage")
    number = 260000 + stage * 1000 + n
    return archive_value(number, text_for(n, stage, size(n)))


def archive_value(number, original):
    return {"sessionId": f"00000000-0000-4000-8000-{number:012d}",
            "operationId": f"11111111-1111-4111-8111-{number:012d}", "schemaVersion": 1,
            "text": original, "startedAt": None, "completedAt": "2026-12-29T13:24:00.000Z"}


def fault_payload(n):
    require(n in (1, 2), "invalid synthetic fault owner")
    return archive_value(269000+n, text_for(n, "fault", 1024))


def archive_request(n, value):
    hdr = auth(n)
    hdr.update({"Content-Type": "application/json", "Idempotency-Key": value["operationId"]})
    return "POST", BASE+"/sessions", json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode(), hdr


def request_for(n, stage, operation):
    if operation == "account":
        return ("GET", BASE+"/account", None, auth(n, expected=False)), {"text": ""}
    value = payload(n, stage)
    if operation == "archive":
        return archive_request(n, value), value
    # 026 intentionally revoked owner 1's discoverable bearer. It retains
    # a real initial bearer; the other 99 have separate live read bearers.
    lane = "initial" if n == 1 else "discoverable"
    if operation == "read":
        return ("GET", BASE+"/sessions/"+value["sessionId"], None, auth(n, lane)), value
    if operation == "sync":
        return ("GET", BASE+"/sync/pull?limit=500", None, auth(n, lane)), value
    raise AssertionError("invalid measured operation")


class InFlight:
    def __init__(self):
        self.lock = threading.Lock()
        self.active = 0
        self.peak = 0

    def start(self):
        with self.lock:
            self.active += 1
            self.peak = max(self.peak, self.active)

    def end(self):
        with self.lock:
            self.active -= 1


def connect(client):
    begun = time.perf_counter_ns()
    try:
        client.connect()
        return (time.perf_counter_ns()-begun)/1e6, True
    except (OSError, http.client.HTTPException):
        return (time.perf_counter_ns()-begun)/1e6, False


def attempt(client, request, tracker, connected, connect_ms):
    tracker.start()
    begun = time.perf_counter_ns()
    response = None
    try:
        if connected:
            method, path, body, hdr = request
            client.request(method, path, body, hdr)
            received = client.getresponse()
            response = received.status, dict(received.getheaders()), received.read()
        duration = (time.perf_counter_ns()-begun)/1e6
        return response, duration, connect_ms
    except (OSError, http.client.HTTPException):
        return None, (time.perf_counter_ns()-begun)/1e6, connect_ms
    finally:
        tracker.end()
        client.close()


def single(request, tracker=None):
    tracker = tracker or InFlight()
    client = http.client.HTTPConnection("127.0.0.1", PORT, timeout=8)
    connect_ms, connected = connect(client)
    return attempt(client, request, tracker, connected, connect_ms)


def response_json(response):
    require(response is not None, "unexpected workload transport error")
    _, hdr, body = response
    require(hdr.get("Cache-Control") == "no-store" and hdr.get("X-Content-Type-Options") == "nosniff" and
            "Access-Control-Allow-Origin" not in hdr, "workload response privacy policy")
    return json.loads(body)


def validate(n, value, operation, request, response, primary):
    if response is None:
        return "transport_error"
    status = response[0]
    method, path, body, hdr = request
    # Validation is deliberately outside timed send/read measurement.
    audit_exchange(method, path, body, hdr, response)
    if status == 503:
        error(response, 503, "temporarily_unavailable")
        return "503"
    if operation == "archive" and status in (200, 201):
        require(not primary or status == 201, "fresh workload operation unexpectedly replayed")
        actual = response_json(response)
        digest = hashlib.sha256(value["text"].encode()).hexdigest()
        expected = {"accountId": owner(n), "sessionId": value["sessionId"], "operationId": value["operationId"],
                    "schemaVersion": 1, "textSha256": digest, "completedAt": value["completedAt"],
                    "originalRevision": "1", "changeSequence": actual["changeSequence"], "result": "archived"}
        require(actual == expected, "workload receipt integrity")
        return "success"
    if operation == "account" and status == 200:
        actual = response_json(response)
        require(actual["accountId"] == owner(n) and "cloud_sync" in actual["entitlements"], "workload account scope/entitlement")
        return "success"
    if operation == "read" and status == 200:
        actual = response_json(response)
        require(actual["accountId"] == owner(n) and actual["sessionId"] == value["sessionId"] and
                actual["text"].encode() == value["text"].encode() and
                actual["textSha256"] == hashlib.sha256(value["text"].encode()).hexdigest() and
                actual["completedAt"] == value["completedAt"], "workload original bytes/account")
        return "success"
    if operation == "sync" and status == 200:
        actual = response_json(response)
        require(actual["accountId"] == owner(n) and not actual["hasMore"] and
                sum(c["sessionId"] == value["sessionId"] and c["kind"] == "archived" for c in actual["changes"]) == 1,
                "workload scoped sync missing exact change")
        return "success"
    return "unexpected_status"


def quantiles(samples):
    if not samples:
        return {"n": 0, "p50": None, "p95": None, "p99": None}
    ordered = sorted(samples)
    return {"n": len(ordered), **{f"p{p}": round(ordered[max(0, math.ceil(len(ordered) * p/100)-1)], 3) for p in (50, 95, 99)}}


def make_report(stage, operation, mode, logical, attempts, finished_ns, begun_ns, tracker, outstanding):
    duration = max((finished_ns-begun_ns)/1e9, 0.000000001)
    categories = ["success", "503", "transport_error", "unexpected_status"]
    counts = {cat: sum(a["category"] == cat for a in attempts) for cat in categories}
    status_counts = {}
    sizes = {}
    for a in attempts:
        status = str(a["status"]) if a["status"] is not None else "transport_error"
        status_counts[status] = status_counts.get(status, 0) + 1
        profile = str(a["bytes"])
        sizes[profile] = sizes.get(profile, 0) + 1
    completed = len(attempts) - counts["transport_error"]
    return {"schemaVersion": 1, "stage": stage, "operation": operation, "mode": mode, "logicalOperations": logical,
            "offered": len(attempts), "completed": completed, "success": counts["success"],
            "unavailable": counts["503"], "transportErrors": counts["transport_error"], "unexpected": counts["unexpected_status"],
            "durationMs": round(duration*1000, 3), "peakClientInFlight": tracker.peak,
            "statusCounts": status_counts, "targetOriginalBytesDistribution": sizes,
            "requestBodyBytes": sum(a["requestBytes"] for a in attempts), "responseBodyBytes": sum(a["responseBytes"] for a in attempts),
            "latencyMs": {cat: quantiles([a["latency"] for a in attempts if a["category"] == cat]) for cat in categories},
            "connectMs": quantiles([a["connect"] for a in attempts]),
            "ratesPerSecond": {"offered": round(len(attempts)/duration, 3), "completed": round(completed/duration, 3),
                               "success": round(counts["success"]/duration, 3)},
            "retryOwners": outstanding, "pythonVersion": platform.python_version()}


def measured_result(n, operation, request, value, result, primary):
    response, latency, connect_ms = result
    category = validate(n, value, operation, request, response, primary)
    return {"owner": n, "category": category, "status": None if response is None else response[0],
            "latency": latency, "connect": connect_ms, "bytes": len(value["text"].encode()),
            "requestBytes": len(request[2] or b""), "responseBytes": 0 if response is None else len(response[2])}


def primary(stage, users, operation, report_path):
    require(LEVELS[stage-1] == users and operation in OPS + COMPARE_OPS, "fixed workload plan")
    tracker = InFlight()
    barrier = threading.Barrier(users+1, timeout=20)
    launch = threading.Event()
    fixtures = {n: request_for(n, stage, operation) for n in range(1, users+1)}

    def worker(n):
        request, _ = fixtures[n]
        client = http.client.HTTPConnection("127.0.0.1", PORT, timeout=8)
        connect_ms, connected = connect(client)
        try:
            barrier.wait()
            require(launch.wait(20), "workload launch barrier timed out")
            return n, attempt(client, request, tracker, connected, connect_ms)
        finally:
            client.close()

    with ThreadPoolExecutor(max_workers=users) as workers:
        jobs = [workers.submit(worker, n) for n in range(1, users+1)]
        barrier.wait()
        begun = time.perf_counter_ns()
        launch.set()
        results = [job.result(timeout=15) for job in jobs]
        finished = time.perf_counter_ns()
    measured = [measured_result(n, operation, *fixtures[n], actual, True) for n, actual in results]
    pending = [a["owner"] for a in measured if a["category"] != "success"]
    report = make_report(stage, operation, "primary", users, measured, finished, begun, tracker, pending)
    report_path.write_text(json.dumps(report, separators=(",", ":")))


def recovery(stage, users, operation, report_path):
    previous = json.loads(report_path.read_text())
    require(previous["stage"] == stage and previous["operation"] == operation and previous["mode"] == "primary", "wrong explicit retry report")
    pending = previous["retryOwners"]
    require(len(pending) == len(set(pending)) and all(1 <= n <= users for n in pending), "bad private retry indices")
    tracker = InFlight()
    measured, outstanding = [], []
    begun = time.perf_counter_ns()
    for n in pending:
        request, value = request_for(n, stage, operation)
        for number in range(3):
            # Explicit, bounded, serial retries of rejected/ambiguous attempts.
            # Same immutable operation identity, no automatic HTTP retry.
            result = single(request, tracker)
            record = measured_result(n, operation, request, value, result, False)
            measured.append(record)
            if record["category"] == "success":
                break
            if record["category"] not in ("503", "transport_error"):
                break
            if number < 2:
                time.sleep(0.02*(number+1))
        if measured[-1]["category"] != "success":
            outstanding.append(n)
    finished = time.perf_counter_ns()
    report = make_report(stage, operation, "recovery", len(pending), measured, finished, begun, tracker, outstanding)
    report_path.write_text(json.dumps(report, separators=(",", ":")))


def plain(request):
    response, _, _ = single(request)
    require(response is not None, "unexpected synthetic HTTP transport failure")
    audit_exchange(*request, response)
    response_json(response)
    return response


def warmup():
    # Separate from measured phases, no durable writes.
    for n in range(1, 6):
        response = plain(("GET", BASE+"/account", None, auth(n, expected=False)))
        require(response[0] == 200 and response_json(response)["accountId"] == owner(n), "warmup account scope")
    print("PASS five sequential account warmups (excluded from load measurements, no writes)")


def comparison_warmup():
    for n in range(1, 6):
        for operation in COMPARE_OPS:
            request, value = request_for(n, 6, operation)
            require(validate(n, value, operation, request, plain(request), False) == "success", "comparison warmup failed")
    require(plain(("GET", READY, None, auth()))[0] == 200, "comparison readiness not healthy")
    print("PASS ten sequential read/account warmups and readiness (excluded from A/B measurements)")


def foreign():
    for n in range(1, 101):
        other = n % 100 + 1
        donor_request, donor_value = request_for(other, 6, "read")
        require(validate(other, donor_value, "read", donor_request, plain(donor_request), False) == "success", "live foreign donor unavailable")
        foreign_request = "GET", donor_request[1], None, auth(n)
        error(plain(foreign_request), 404, "not_found")
        require(validate(other, donor_value, "read", donor_request, plain(donor_request), False) == "success", "donor lost after refusal")
    print("PASS exactly 100 actual distinct-owner HTTP refusal probes and 200 live positive donor reads")


def wait_label(marker, label, seconds=5):
    until = time.monotonic()+seconds
    while time.monotonic() < until:
        if label in marker.read_text().splitlines():
            return
        time.sleep(0.005)
    raise AssertionError("synthetic fault witness not observed: "+label)


def fault(n, marker):
    value = fault_payload(n)
    request = archive_request(n, value)
    done = threading.Event()
    outcome = []

    def target():
        try:
            outcome.append(single(request))
        finally:
            done.set()

    with ThreadPoolExecutor(max_workers=1) as worker:
        future = worker.submit(target)
        wait_label(marker, "blocked")
        require(not done.is_set(), "fault target not concurrently in flight")
        other = 3-n
        neighbor_request, neighbor_value = request_for(other, 6, "read")
        require(validate(other, neighbor_value, "read", neighbor_request, plain(neighbor_request), False) == "success", "neighbor read unavailable during owner-lock fault")
        ready = plain(("GET", READY, None, auth()))
        require(ready[0] == 200 and response_json(ready) == {"status": "ok"}, "readiness failed during owner-lock work")
        require(not done.is_set(), "neighbor did not complete during observed target fault")
        with marker.open("a") as out:
            out.write("neighbor-done\n")
        future.result(timeout=8)
    require(len(outcome) == 1 and outcome[0][0] is not None, "fault target transport response missing")
    response, latency, connect_ms = outcome[0]
    audit_exchange(*request, response)
    error(response, 503, "temporarily_unavailable")
    aggregate = {"kind": "lock_timeout" if n == 1 else "terminated_blocked_connection", "targetStatus": 503,
                 "targetLatencyMs": round(latency, 3), "connectMs": round(connect_ms, 3), "neighborReadStatus": 200,
                 "readinessStatus": 200}
    print("GENESIS_HTTP_FAULT " + json.dumps(aggregate, separators=(",", ":")))
    print("PASS observed concurrent owner-lock fault target503, independent neighbor read and readiness200")


def fault_retry(n):
    value = fault_payload(n)
    request = archive_request(n, value)
    first = plain(request)
    require(first[0] == 201 and validate(n, value, "archive", request, first, True) == "success", "fault explicit retry did not newly archive")
    replay = plain(request)
    require(replay[0] == 200 and response_json(replay) == response_json(first), "fault explicit same operation replay changed receipt")
    lane = "initial" if n == 1 else "discoverable"
    read = "GET", BASE+"/sessions/"+value["sessionId"], None, auth(n, lane)
    require(validate(n, value, "read", read, plain(read), False) == "success", "fault recovered exact original missing")
    print("PASS explicit post-fault same-operation retry201/replay200/independent exact read")


if __name__ == "__main__":
    if MODE in ("primary", "recovery"):
        stage, users, operation, report = int(sys.argv[3]), int(sys.argv[4]), sys.argv[5], Path(sys.argv[6])
        require(1 <= stage <= 6 and LEVELS[stage-1] == users and operation in OPS, "invalid fixed workload parameters")
        (primary if MODE == "primary" else recovery)(stage, users, operation, report)
    elif MODE in ("compare-primary", "compare-recovery"):
        stage, users, operation, report = int(sys.argv[3]), int(sys.argv[4]), sys.argv[5], Path(sys.argv[6])
        require(1 <= stage <= 6 and LEVELS[stage-1] == users and operation in COMPARE_OPS, "invalid fixed comparison parameters")
        (primary if MODE == "compare-primary" else recovery)(stage, users, operation, report)
    elif MODE == "compare-warmup":
        comparison_warmup()
    elif MODE == "warmup":
        warmup()
    elif MODE == "foreign":
        foreign()
    elif MODE == "fault":
        fault(int(sys.argv[3]), Path(sys.argv[4]))
    elif MODE == "fault-retry":
        fault_retry(int(sys.argv[3]))
    else:
        raise AssertionError("invalid synthetic workload mode")
