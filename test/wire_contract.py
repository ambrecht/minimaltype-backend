"""Audit actual HTTP exchanges against the single reviewed OpenAPI document.

Operation IDs below are the implemented-scope manifest, not duplicate route,
schema or status definitions. All path/method/header/body/response rules are
derived from the source contract. Future operations are exercised only to
prove that they remain unavailable in this isolated test binary.
"""
import json
import pathlib
import re
import uuid
from urllib.parse import urlsplit, parse_qs

import jsonschema
from referencing import Registry, Resource

CONTRACT_ROOT = pathlib.Path("contracts")
CONTRACT = json.loads((CONTRACT_ROOT / "openapi.yaml").read_text())
PREFIX = CONTRACT["servers"][0]["url"]
IMPLEMENTED = {
    "requestMagicLink", "redeemMagicLink", "logout",
    "getAccount", "archiveSession", "readOriginal", "pullChanges", "snapshot", "exportSnapshot",
}
OBSERVED = set()
SUCCESS = set()
PLANNED_OBSERVED = set()
SCHEMA_REGISTRY = Registry().with_resources(
    (schema["$id"], Resource.from_contents(schema))
    for schema in (json.loads(path.read_text()) for path in (CONTRACT_ROOT / "schemas").glob("*.json"))
    if "$id" in schema
)
OPERATIONS = {
    (method.upper(), path): operation
    for path, methods in CONTRACT["paths"].items()
    for method, operation in methods.items()
}


def require(condition, label):
    if not condition:
        raise AssertionError(label)


def resolve_schema(reference):
    return json.loads((CONTRACT_ROOT / reference.removeprefix("./")).read_text())


def verify_schema(value, schema, label):
    try:
        if "$ref" in schema:
            schema = resolve_schema(schema["$ref"])
        jsonschema.Draft202012Validator(schema, registry=SCHEMA_REGISTRY,
                                          format_checker=jsonschema.FormatChecker()).validate(value)
    except Exception:
        # Never include payload or bearer in a test error.
        raise AssertionError("OpenAPI schema mismatch: " + label) from None


def match_operation(method, path):
    relative = urlsplit(path).path
    if not relative.startswith(PREFIX + "/"):
        return None
    relative = relative[len(PREFIX):]
    exact = OPERATIONS.get((method, relative))
    if exact:
        return exact, {}
    for (candidate_method, template), operation in OPERATIONS.items():
        if candidate_method != method or "{" not in template:
            continue
        pattern = re.sub(r"\{([A-Za-z0-9_]+)\}", r"(?P<\1>[^/]+)", template)
        matched = re.fullmatch(pattern, relative)
        if matched:
            return operation, matched.groupdict()
    return None


def audit_exchange(method, path, body, request_headers, result):
    matched = match_operation(method, path)
    if matched is None:
        return
    operation, path_parameters = matched
    name = operation["operationId"]
    status, headers, response_body = result
    if name not in IMPLEMENTED:
        require(not 200 <= status < 300, "unimplemented operation unexpectedly succeeded: " + name)
        PLANNED_OBSERVED.add(name)
        return
    OBSERVED.add(name)
    declared = operation["responses"].get(str(status))
    require(declared is not None, "undocumented status: " + name)
    response_content = declared.get("content", {})
    normalized = {key.lower(): value for key, value in headers.items()}
    if response_content:
        content_type = normalized.get("content-type", "").split(";", 1)[0].strip()
        require(content_type in response_content, "response content type: " + name)
        verify_schema(json.loads(response_body), response_content[content_type]["schema"], name)
    else:
        require(response_body == b"", "unexpected response body: " + name)
    require(normalized.get("cache-control") == "no-store", "private cache policy: " + name)

    if not 200 <= status < 300:
        return
    SUCCESS.add(name)
    supplied = {key.lower(): value for key, value in request_headers.items()}
    for parameter in operation.get("parameters", []):
        if parameter["in"] == "header":
            value = supplied.get(parameter["name"].lower())
        elif parameter["in"] == "path":
            value = path_parameters.get(parameter["name"])
        elif parameter["in"] == "query":
            values = parse_qs(urlsplit(path).query, keep_blank_values=True).get(parameter["name"], [])
            require(len(values) <= 1, "duplicate query parameter: " + name)
            value = values[0] if values else None
            if value is not None and parameter["schema"].get("type") == "integer":
                value = int(value)
        else:
            continue
        if parameter.get("required"):
            require(value is not None, "required request parameter: " + name + "/" + parameter["name"])
        if value is not None:
            verify_schema(value, parameter["schema"], name + "/" + parameter["name"])
    if operation.get("security", CONTRACT.get("security")):
        require(supplied.get("authorization", "").startswith("Bearer "), "missing bearer: " + name)
    if "requestBody" in operation:
        media = supplied.get("content-type")
        allowed = operation["requestBody"]["content"]
        require(media in allowed, "request content type: " + name)
        verify_schema(json.loads(body), allowed[media]["schema"], name + "/request")


def probe_planned_routes(port, grant, send):
    for (method, path), op in OPERATIONS.items():
        if op["operationId"] in IMPLEMENTED:
            continue
        target = PREFIX + re.sub(r"\{[^}]+\}", str(uuid.uuid4()), path)
        headers = {
            "Host": "minimaltype-backend.invalid",
            "Authorization": "Bearer " + grant["accessToken"],
            "X-Expected-Account": grant["accountId"],
            "Idempotency-Key": str(uuid.uuid4()),
        }
        body = b"{}" if method in ("POST", "PATCH") else None
        if body is not None:
            headers["Content-Type"] = "application/json"
        result = send(port, method, target, body, headers)
        require(not 200 <= result[0] < 300, "planned operation enabled: " + op["operationId"])


def finish_audit():
    all_operations = {op["operationId"] for op in OPERATIONS.values()}
    require(IMPLEMENTED <= all_operations, "implemented scope drifted from OpenAPI")
    require(SUCCESS == OBSERVED == IMPLEMENTED, "not all implemented operations exercised successfully")
    require(PLANNED_OBSERVED == all_operations - IMPLEMENTED, "not all planned operations refused")
    print("PASS OpenAPI-derived actual positive/error responses and required headers for "
          + str(len(IMPLEMENTED)) + " operations; " + str(len(PLANNED_OBSERVED)) + " planned operations refused")
