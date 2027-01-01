# Private owner-scoped search candidates

Production candidate only, not public BFF. Exact archive service key,
canonical production bearer, expected account and same-connection owner
transaction with ReadOwnArchive; paid cloud entitlement expiry does not
remove read access. POST bodies avoid private search queries in URLs.
Use /api/v2/search {query,limit,afterSessionId:null}, exact UTF-8 no NUL,
nonblank <=1000 scalar characters/4000 bytes, limit1..100. Response has
sessionIds (candidate IDs), nextAfterSessionId, pending, failed. Continue
with exact returned ID (not authority), UUID order, mutable derived view.
No snippets or full text; independently GET exact original and verify
bytes/hash. Plain simple-language lexeme AND within one bounded chunk;
not exact substring/phrase semantics, long words can split, no promise of
cross-chunk all-terms match. Trashed and nonindexed jobs are not returned.
Pending/failed flags prevent silently presenting incomplete index as complete.
No raw query/text/token/owner in runtime logs or aggregate metrics.
Existing v1 planned search route/schema remains unchanged.

POST /api/v2/search/rebuild {sessionId} uses prior same owner authority,
coalesces pending and repeats within one minute; 204 queued/coalesced, 404
not own retained job. Only derived rows are replaced atomically by worker;
original/state/receipt/change remain immutable. A failed rebuild retains
old projection but is excluded from query until indexed. Existing durable
retry policy 2^attempt seconds, max5 then failed fixed classification.
Rebuild is opt-in; no automatic retry storm.

Single supervised server worker has separate restricted SCRAM login and
a single utilized role-pool work handle out of the existing 3 operations
reserve (2 remain; DB cap12 unchanged). Its dormant pool probe is never
opened. No separate process infrastructure or public health dependency;
derived failure cannot block local WRITE or archive on purpose, but owner
lock and bounded DB resource contention are measured, not SLA. Narrow
NOLOGIN picker returns at most one due active owner UUID, no original.
Owner-before-job lock and transaction-local RLS, explicit source digest/
UTF16 revalidation, bounded chunks, savepoint atomic replacement and retry.
Only source columns/select and derived projection/chunks writes/job
metadata; no auth/session/receipt/state/table original mutation rights.
Trusted worker can set owner GUC (not an independent sandbox against a
compromised worker). Never start against actual host without approval.
