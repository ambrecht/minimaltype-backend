"""Validate API document structure via pinned official OpenAPI schema; schemas/ validated separately."""
import hashlib,json,pathlib,sys
from jsonschema import Draft202012Validator,FormatChecker
root=pathlib.Path(__file__).resolve().parents[1]
meta=pathlib.Path(sys.argv[1]).read_bytes()
assert hashlib.sha256(meta).hexdigest()=='4751a7777357b26b09a9a61b9addd08081de2e65cf80d3ae0df2b4cd931b2d7b','official schema digest differs'
schema=json.loads(meta); instance=json.loads((root/'openapi.yaml').read_text())
errors=list(Draft202012Validator(schema,format_checker=FormatChecker()).iter_errors(instance))
for e in errors: print(list(e.path),e.message)
print(schema['$id'], 'OAS structure errors:',len(errors));assert not errors
