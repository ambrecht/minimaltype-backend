"""Concrete HTTP, contract and disposable database helpers for the lab."""
import contextlib
import http.client
import json
import pathlib
import subprocess

import jsonschema
from wire_contract import audit_exchange

SCHEMAS = pathlib.Path("contracts/schemas")
PSQL = "/tmp/mt-toolchain/usr/lib/postgresql/17/bin/psql"
ADMIN = subprocess.check_output(["id", "-un"], text=True).strip()


def require(condition, label):
    if not condition:
        raise AssertionError(label)


def db_query(sql):
    result = subprocess.run(
        [PSQL, "-X", "-h", "127.0.0.1", "-p", "58717", "-U", ADMIN,
         "-d", "mt_genesis_lab", "-At", "-F", "|", "-v", "ON_ERROR_STOP=1",
         "-c", sql],
        capture_output=True, text=True, check=True,
    )
    return result.stdout.strip()


def counts():
    return db_query(
        "SELECT (SELECT count(*) FROM genesis.accounts),"
        "(SELECT count(*) FROM genesis.identities),"
        "(SELECT count(*) FROM genesis.auth_sessions),"
        "(SELECT count(*) FROM genesis.login_challenges WHERE used_at IS NOT NULL)"
    )


def request(port, method, path, body=None, headers=None, chunked=False):
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=8)) as client:
        client.request(method, path, body, headers or {}, encode_chunked=chunked)
        response = client.getresponse()
        result = response.status, dict(response.getheaders()), response.read()
        audit_exchange(method, path, body, headers or {}, result)
        return result


def validate_schema(body, name):
    try:
        instance = json.loads(body)
        schema = json.loads((SCHEMAS / name).read_text())
        jsonschema.Draft202012Validator(schema, format_checker=jsonschema.FormatChecker()).validate(instance)
        return instance
    except Exception:
        raise AssertionError("response schema failed: " + name) from None


def error(response, status, code):
    actual, headers, body = response
    require(actual == status, "unexpected error status")
    require(headers.get("Cache-Control") == "no-store", "error cache policy")
    require("Access-Control-Allow-Origin" not in headers, "unexpected CORS permission")
    value = validate_schema(body, "error.json")
    require(value["error"] == code, "unexpected error code")
    require(value["retryable"] == (status in (429, 503)), "incorrect retry semantics")

