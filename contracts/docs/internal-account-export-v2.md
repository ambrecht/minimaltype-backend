# Private full account archive artifact v2

Actual candidate-only GET /api/v2/export/account. Production archive scope key
and virtual Host on real IPv4 loopback, canonical current production bearer
and X-Expected-Account required. Exact path, no body/query/conditional/range
headers. Foreign expected account 403, invalid/expired/revoked current session
401, malformed 400, too large 413 (explicit refusal), changed epoch 410,
temporary resource/SQL/deadline failure 503. Successful result:
`200 application/x-ndjson; charset=utf-8`, no-store, private attachment
`minimaltype-account-export.ndjson`. Never a public URL/shared storage path.

Only one artifact permitted at a time (also within existing archive admission2
and role-specific work pool). At most 64MiB, 1,000,000 preceding records and
60s monotonic preparation guard, existing SQL 4s/lock1s/idle5s deadlines,
16 cursor rows per bounded fetch and ≤128KiB raw per binary fragment.
The stage's private temp filesystem is bounded 96MiB, no executable mount.
These are explicit candidate bounds, not infinite-volume, hard OS/network
deadline, production throughput or SLA claims. Oversized legal accounts
receive refusal rather than partial/falsely complete export; resumable larger
artifact policy remains an operational gate. No DB transaction spans requests.

## Consistent snapshot and release

Only opaque typed production context. The same restricted archive connection
sets transaction-local owner and verifies active account/current production
bearer/export capability in *one* repeatable-read read-only snapshot. Every
explicit static query has owner predicate + existing FORCE RLS, bounded
per-fetch cursor and category limits. Paid Cloud expiry does not remove
ExportOwnArchive. A long owner lock is deliberately not held while writing:
all intermediate output remains in an exclusively allocated 0700 private
directory/0600 temp file. After full byte/record/time bounds and footer/close,
the RR transaction ends; fresh normally authorized RC owner lock, same
credential/owner, active account and epoch/current sequence recheck must
succeed before returning any bytes. Revocation/expiry/epoch failure/cancel/
resource fault never exposes intermediate bytes. Authorization linearizes at
this final check; a later revoke cannot recall an already authorized response.
Cleanup is scoped through actual WAI file-response callback (also failure/
disconnect). No partial HTTP range/conditional result is allowed.

## NDJSON schema, exact byte manifest

Each line compact JSON followed by one LF. Client validates exact allowlisted
fields/types and owner/frozen identity, every original/refine binary descriptor
and contiguous offset/fragment digest, strict canonical Base64URL (no padding),
whole original/revision SHA-256, byte length, UTF-8/UTF-16 units, unique
session/revision/link/receipt/change identities. No normalization. All numeric
IDs/sequence/count/bytes/offset requiring exact int64 use canonical decimal
strings; schemaVersion/utf16Units/metadataVersion use JSON integers.
Timestamp encoding is explicit finite UTC calendar time with six fractional
digits and AD/BC era (e.g. `2026-12-29T13:26:00.123456Z AD`), preserves
PostgreSQL expanded years/BC without JS-Date/RFC3339 assumptions; missing
started/trashed time null; nonfinite timestamps refuse rather than truncate.

Header:
```json
{"type":"header","schemaVersion":1,"accountId":"<uuid>","epoch":"<uuid>","highWater":"0","timestampEncoding":"UTC-microseconds-with-era"}
```

Exactly these categories follow (not a raw DB/table dump):

| type | Fields besides type |
|---|---|
| account | accountId, state, createdAt, epoch, highWater |
| entitlement | entitlement, validUntil |
| originalFragment | sessionId, schemaVersion, archiveSequence, byteLength, utf16Units, textSha256, startedAt, completedAt, archivedAt, offset, bytesBase64Url, fragmentSha256 |
| sessionState | sessionId, revision, trashedAt, title, tags, status, metadataVersion, extensions |
| refineFragment | sessionId, revisionId, parentRevisionId, byteLength, utf16Units, textSha256, createdAt, offset, bytesBase64Url, fragmentSha256 |
| sessionLink | sourceId, targetId, kind |
| receipt | operationId, sessionId, kind, changeSequence, committedAt, textSha256, originalRevision, result, schemaVersion, completedAt (receipt JSON allowlist string-or-null) |
| change | sequence, kind, sessionId, revisionId, resourceRevision, createdAt |

Completion is last line, with no trailing other records:
```json
{"type":"completion","schemaVersion":1,"accountId":"<uuid>","epoch":"<uuid>","highWater":"0","recordCount":"1","precedingBytes":"123","counts":{"header":1},"sha256":"<hex64>"}
```
SHA256 covers **exact raw bytes** of all preceding lines including each LF,
not reserialized JSON. precedingBytes and recordCount exclude footer. Counts
includes header and every actual category record, fragments count as records.
Client must independently validate footer/manifest and all originals/revisions
before reporting success or finalizing download (temporary partial file is
not an accepted backup); a transport truncation/invalid manifest fails closed.
Authenticated transport plus SHA manifest is integrity, not a cryptographic
proof of human authorship or server honesty; no signing secret exposed.

Not included: derived search projection, sync snapshot/cache, raw auth session/
credential/handle/key/token/challenge/secret or internal idempotency request
digests. Tombstones/purged-operation and legacy mappings explicitly excluded
pending product/retention policy, never resurrect deleted original. Browser
local unsynced text has separate local-first export. No account-deletion,
recovery, public enablement or legal data-access/retention claim. Full export
gate remains subject to category policy, actual UI/device/host acceptance and
resource limit evidence; original-only v2 and old s1 remain unchanged.
