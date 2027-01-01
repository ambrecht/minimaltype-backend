"""Open-loop paced synthetic mixed archive/read/sync, fixed lab policy only.

Every scheduled arrival has a terminal record even if driver capacity or
launch lateness drops it. The scheduler never waits for a worker or catches
up missed starts. Only aggregate metrics leave the trusted child; private
index/outcome list is consumed by independent SQL evidence checks.
"""
from concurrent.futures import ThreadPoolExecutor
import http.client
import importlib.util
import json
from pathlib import Path
import sys
import threading
import time

from http_support import require

# Shared exact synthetic fixture and HTTP contract validation, not a second
# transport implementation. The fixed path is this checked source tree.
SPEC = importlib.util.spec_from_file_location("synthetic_archive_driver", Path(__file__).with_name("prod-archive-load.py"))
load = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(load)
PORT = int(sys.argv[1])
MODE = sys.argv[2]
RATES = (5, 20, 60)
WINDOW_SECONDS = 8
DEADLINE_NS = 1_000_000_000
WORKERS = 16
OPERATIONS = ("archive", "read", "sync")


def number(arm, stage, index):
    require(1 <= arm <= 4 and 1 <= stage <= 3 and 0 <= index < RATES[stage-1]*WINDOW_SECONDS, "invalid paced fixture index")
    return 280000+arm*2000+stage*500+index


def request_for(arm, stage, index):
    n = index % 100+1
    operation = OPERATIONS[index % len(OPERATIONS)]
    if operation != "archive":
        request, value = load.request_for(n, 6, operation)
        return n, operation, request, value
    prefix = f"Synthetic paced HTTP author {n} arm {arm} stage {stage} index {index} — e\u0301 文字 😀\r\n\x00"
    original = prefix+"x"*(load.size(n)-len(prefix.encode()))
    value = load.archive_value(number(arm, stage, index), original)
    return n, operation, load.archive_request(n, value), value


def now_ns():
    return time.perf_counter_ns()


def milliseconds(ns):
    return round(max(0, ns)/1e6, 3)


def sleep_until(instant):
    while True:
        remaining = instant-now_ns()
        if remaining <= 0:
            return
        time.sleep(remaining/1e9)


def attempt(request, value, n, operation, position, deadline, tracker):
    begun = now_ns()
    if begun >= deadline:
        return None, begun
    # Bound socket timeouts by remaining logical budget. Per-socket timeout
    # is not a hard full-operation deadline; actual late completions counted.
    client = http.client.HTTPConnection("127.0.0.1", PORT, timeout=max(0.001, min(2, (deadline-begun)/1e9)))
    connect_ms, connected = load.connect(client)
    response = None
    response_ms = None
    sent = False
    try:
        if connected:
            tracker.start()
            try:
                send_begun = now_ns()
                if send_begun >= deadline:
                    category = "deadline_before_send"
                    finished = send_begun
                else:
                    sent = True
                    try:
                        method, path, body, hdr = request
                        client.request(method, path, body, hdr)
                        received = client.getresponse()
                        response = received.status, dict(received.getheaders()), received.read()
                    except (OSError, http.client.HTTPException):
                        pass
                    finished = now_ns()
                    response_ms = milliseconds(finished-send_begun)
                    category = load.validate(n, value, operation, request, response, position == 0)
            finally:
                tracker.end()
        else:
            category = "transport_error"
            finished = now_ns()
    finally:
        client.close()
    return {"category": category, "status": None if response is None else response[0], "sent": sent,
            "attemptMs": milliseconds(finished-begun), "responseMs": response_ms,
            "connectMs": connect_ms, "requestBytes": len(request[2] or b"") if sent else 0,
            "responseBytes": 0 if response is None else len(response[2]),
            "finishedBeforeDeadline": finished <= deadline}, finished


def terminal(index, scheduled, operation, reason, launch=None, worker_start=None, records=None, finished=None, last_attempt_finish=None):
    records = records or []
    finished = now_ns() if finished is None else finished
    acknowledged = bool(records and records[-1]["category"] == "success")
    within_deadline = acknowledged and records[-1]["finishedBeforeDeadline"]
    first_success = bool(records and records[0]["category"] == "success")
    return {"index": index, "operation": operation, "terminal": reason, "launched": launch is not None,
            "acknowledged": acknowledged, "withinDeadline": within_deadline,
            "firstSuccess": first_success, "firstWithinDeadline": first_success and records[0]["finishedBeforeDeadline"],
            "attempts": records, "plannedToTerminalMs": milliseconds(finished-scheduled),
            "plannedToAcknowledgedResponseMs": milliseconds(last_attempt_finish-scheduled) if acknowledged else None,
            "launchLagMs": None if launch is None else milliseconds(launch-scheduled),
            "workerLagMs": None if worker_start is None else milliseconds(worker_start-scheduled)}


def worker(arm, stage, index, scheduled, launched_at, maximum_attempts, permits, workers, attempts):
    workers.start()
    started = now_ns()
    deadline = scheduled+DEADLINE_NS
    records = []
    finished = started
    try:
        n, operation, request, value = request_for(arm, stage, index)
        for position in range(maximum_attempts):
            if now_ns() >= deadline:
                break
            record, observed_finish = attempt(request, value, n, operation, position, deadline, attempts)
            if record is None:
                break
            finished = observed_finish
            records.append(record)
            if record["category"] not in ("503", "transport_error"):
                break
            if position+1 < maximum_attempts:
                # Explicit same immutable operation UUID/bytes. Deterministic
                # independent jitter pattern, same stage/index across arms.
                jitter_ns = (20+((stage*1009+index*73+position*31) % 41))*(position+1)*1_000_000
                retry_at = now_ns()+jitter_ns
                if retry_at >= deadline:
                    break
                sleep_until(retry_at)
        reason = "expired_before_attempt" if not records else ("acknowledged" if records[-1]["category"] == "success" else "failed")
        return terminal(index, scheduled, operation, reason, launched_at, started, records, now_ns(), finished if records else None)
    finally:
        workers.end()
        permits.release()


def summarize(records):
    attempts = [item for record in records for item in record["attempts"]]
    ack = sum(r["acknowledged"] for r in records)
    within = sum(r["withinDeadline"] for r in records)
    counts = {category: sum(a["category"] == category for a in attempts) for category in ("success", "503", "transport_error", "unexpected_status", "deadline_before_send")}
    status_counts = {}
    for a in attempts:
        key = str(a["status"]) if a["status"] is not None else a["category"]
        status_counts[key] = status_counts.get(key, 0)+1
    attempted = sum(bool(r["attempts"]) for r in records)
    return {"planned": len(records), "launched": sum(r["launched"] for r in records),
            "droppedLate": sum(r["terminal"] == "driver_late" for r in records),
            "droppedNoWorker": sum(r["terminal"] == "driver_no_worker" for r in records),
            "expiredBeforeAttempt": sum(r["terminal"] == "expired_before_attempt" for r in records),
            "attemptedLogical": attempted, "sentLogical": sum(any(a["sent"] for a in r["attempts"]) for r in records), "acknowledged": ack, "withinDeadline": within,
            "lateAcknowledged": ack-within, "firstSuccess": sum(r["firstSuccess"] for r in records),
            "firstWithinDeadline": sum(r["firstWithinDeadline"] for r in records),
            "attempts": len(attempts), "sentAttempts": sum(a["sent"] for a in attempts), "retries": len(attempts)-attempted,
            "connectNoSendAttempts": sum(a["category"] == "transport_error" and not a["sent"] for a in attempts),
            "failedLogical": attempted-ack, "attemptOutcomes": counts, "statusCounts": status_counts,
            "requestBodyBytes": sum(a["requestBytes"] for a in attempts), "responseBodyBytes": sum(a["responseBytes"] for a in attempts),
            "scheduledToTerminalMs": {"all": load.quantiles([r["plannedToTerminalMs"] for r in records]),
                 "withinDeadline": load.quantiles([r["plannedToTerminalMs"] for r in records if r["withinDeadline"]]),
                 "lateAcknowledged": load.quantiles([r["plannedToTerminalMs"] for r in records if r["acknowledged"] and not r["withinDeadline"]]),
                 "failed": load.quantiles([r["plannedToTerminalMs"] for r in records if r["terminal"] == "failed"]),
                 "driverDropped": load.quantiles([r["plannedToTerminalMs"] for r in records if not r["launched"]]),
                 "firstAttemptExpired": load.quantiles([r["plannedToTerminalMs"] for r in records if r["terminal"] == "expired_before_attempt"])},
            "scheduledToAcknowledgedResponseMs": {"withinDeadline": load.quantiles([r["plannedToAcknowledgedResponseMs"] for r in records if r["withinDeadline"]]),
                 "lateAcknowledged": load.quantiles([r["plannedToAcknowledgedResponseMs"] for r in records if r["acknowledged"] and not r["withinDeadline"]])},
            "launchLagMs": load.quantiles([r["launchLagMs"] for r in records if r["launchLagMs"] is not None]),
            "workerLagMs": load.quantiles([r["workerLagMs"] for r in records if r["workerLagMs"] is not None]),
            "attemptResponseMs": {kind: load.quantiles([a["responseMs"] for a in attempts if a["category"] == kind and a["responseMs"] is not None]) for kind in counts},
            "attemptFullMs": {kind: load.quantiles([a["attemptMs"] for a in attempts if a["category"] == kind]) for kind in counts},
            "connectMs": load.quantiles([a["connectMs"] for a in attempts])}


def phase(arm, stage, maximum_attempts, report):
    require(1 <= arm <= 4 and 1 <= stage <= 3 and maximum_attempts in (1, 3), "invalid fixed paced workload plan")
    rate = RATES[stage-1]
    count = rate*WINDOW_SECONDS
    # Never wait for a worker and never replay a missed scheduled start.
    # Drop an arrival late by > one interval or 25ms, whichever is smaller.
    late_ns = min(25_000_000, 1_000_000_000//rate)
    permits = threading.BoundedSemaphore(WORKERS)
    workers, attempts = load.InFlight(), load.InFlight()
    jobs, dropped = [], []
    with ThreadPoolExecutor(max_workers=WORKERS) as executor:
        begun = now_ns()+100_000_000
        for index in range(count):
            scheduled = begun+index*1_000_000_000//rate
            sleep_until(scheduled)
            observed = now_ns()
            operation = OPERATIONS[index % len(OPERATIONS)]
            if observed-scheduled > late_ns:
                dropped.append(terminal(index, scheduled, operation, "driver_late", finished=observed))
            elif not permits.acquire(blocking=False):
                dropped.append(terminal(index, scheduled, operation, "driver_no_worker", finished=observed))
            else:
                try:
                    jobs.append(executor.submit(worker, arm, stage, index, scheduled, observed, maximum_attempts, permits, workers, attempts))
                except BaseException:
                    permits.release()
                    raise
        scheduler_done = now_ns()
        sleep_until(begun+WINDOW_SECONDS*1_000_000_000)
        records = dropped+[job.result(timeout=10) for job in jobs]
        drained = now_ns()
    records.sort(key=lambda r:r["index"])
    require([r["index"] for r in records] == list(range(count)), "missing scheduled logical arrival")
    total = summarize(records)
    per_op = {op: summarize([r for r in records if r["operation"] == op]) for op in OPERATIONS}
    actual = max((drained-begun)/1e9, 0.000001)
    summary = {"schemaVersion": 1, "arm": arm, "stage": stage, "plannedRatePerSecond": rate,
               "plannedWindowMs": WINDOW_SECONDS*1000, "logicalDeadlineMs": DEADLINE_NS//1_000_000,
               "driverLateThresholdMs": milliseconds(late_ns), "workerLimit": WORKERS,
               "maximumAttempts": maximum_attempts, "actualSchedulerDurationMs": milliseconds(scheduler_done-begun),
               "actualDrainDurationMs": milliseconds(drained-begun), "peakDriverWorkers": workers.peak,
               "peakClientRequests": attempts.peak,
               "actualRatesPerSecond": {"planned": round(count/actual,3), "launched": round(total["launched"]/actual,3),
                    "attempts": round(total["attempts"]/actual,3), "sentAttempts": round(total["sentAttempts"]/actual,3),
                    "firstSuccess": round(total["firstSuccess"]/actual,3), "acknowledged": round(total["acknowledged"]/actual,3), "withinDeadline": round(total["withinDeadline"]/actual,3)},
               "total": total, "perOperation": per_op}
    # The private index list enables independent persisted evidence. Never
    # output raw request, token, UUID, receipt, original or per-user metrics.
    private = [{"index": r["index"], "operation": r["operation"], "attempts": len(r["attempts"]), "sentAttempts": sum(a["sent"] for a in r["attempts"]),
                "acknowledged": r["acknowledged"], "withinDeadline": r["withinDeadline"],
                "firstSuccess": r["firstSuccess"], "firstWithinDeadline": r["firstWithinDeadline"],
                "terminal": r["terminal"]} for r in records]
    report.write_text(json.dumps({"summary": summary, "logical": private}, separators=(",", ":")))


def readback(arm, stage, report):
    # Indices come from the independent SQL observer's durable row set,
    # not from a successful HTTP response. No retry/replay writes here.
    indices = json.loads(report.read_text())["durableIndices"]
    require(len(indices) == len(set(indices)), "duplicate paced durable readback index")
    for index in indices:
        n, operation, _, value = request_for(arm, stage, index)
        require(operation == "archive", "invalid paced durable readback operation")
        lane = "initial" if n == 1 else "discoverable"
        request = "GET", load.BASE+"/sessions/"+value["sessionId"], None, load.auth(n, lane)
        require(load.validate(n, value, "read", request, load.plain(request), False) == "success", "independent paced durable original missing")
    print("PASS independent paced HTTP exact original readback for every SQL-observed durable write")


def self_test():
    # Deterministic contract-only checks; never open a socket. The real paced
    # run separately measures actual deadline outcomes (often zero no-send).
    from unittest.mock import patch

    class FakeClient:
        def __init__(self):
            self.closed = False
        def request(self, *args):
            raise AssertionError("expired synthetic request must not be sent")
        def close(self):
            self.closed = True

    tracker = load.InFlight()
    with patch(__name__+".now_ns", return_value=100):
        record, _ = attempt(("GET", "/", None, {}), {"text":""}, 1, "read", 0, 100, tracker)
        require(record is None, "attempt started after observed deadline")
    client = FakeClient()
    with patch(__name__+".now_ns", side_effect=[10, 101]), patch.object(http.client, "HTTPConnection", return_value=client), patch.object(load, "connect", return_value=(0.1, True)):
        record, finish = attempt(("GET", "/", None, {}), {"text":""}, 1, "read", 0, 100, tracker)
    require(client.closed and finish == 101 and record["category"] == "deadline_before_send" and not record["sent"] and record["responseMs"] is None, "connect crossed deadline and request was not classified unsent")
    fake_ack = {"category":"success", "status":200, "sent":True,"attemptMs":5,"responseMs":4,"connectMs":1,"requestBytes":0,"responseBytes":2,"finishedBeforeDeadline":True}
    accepted = terminal(0,0,"read","acknowledged",0,0,[fake_ack],20_000_000,5_000_000)
    dropped_late = terminal(1,0,"read","driver_late",finished=30_000_000)
    dropped_full = terminal(2,0,"read","driver_no_worker",finished=1_000_000)
    no_send = terminal(3,0,"read","failed",0,0,[record],200,101)
    counts = summarize([accepted,dropped_late,dropped_full,no_send])
    require(accepted["plannedToTerminalMs"] == 20 and accepted["plannedToAcknowledgedResponseMs"] == 5 and counts["planned"] == 4 and counts["droppedLate"] == 1 and counts["droppedNoWorker"] == 1 and counts["attempts"] == 2 and counts["sentAttempts"] == 1 and counts["attemptOutcomes"]["deadline_before_send"] == 1, "paced terminal/drop/no-send metric contract")
    print("PASS deterministic paced deadline-before-start/no-send, separate terminal/response timing and dropped-denominator accounting")


if __name__ == "__main__":
    if MODE == "phase":
        phase(int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]), Path(sys.argv[6]))
    elif MODE == "self-test":
        self_test()
    elif MODE == "readback":
        readback(int(sys.argv[3]), int(sys.argv[4]), Path(sys.argv[5]))
    elif MODE == "ready":
        require(load.plain(("GET", load.READY, None, load.auth()))[0] == 200, "paced readiness not healthy")
    elif MODE == "warmup":
        load.comparison_warmup()
    else:
        raise AssertionError("invalid paced synthetic workload mode")
