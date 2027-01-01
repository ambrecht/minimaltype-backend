# Private-test confirmed publication foundation, not a live stream

Default disabled. Only explicit `MT_PROD_STAGE_LIVE_TEST_ENABLE=1` on
the guarded private stage runtime permits these three internal archive-key
POST paths; no public BFF, viewer, stream/SSE, unlisted/public visibility,
or actual publication. Wrong flags fail closed. Legacy planned v1 routes
and current production/private deployment unchanged.

Exact scoped production bearer plus canonical X-Expected-Account required.
Canonical Idempotency-Key UUID equals operationId in exact bounded JSON
body. Start requires visibility private-test and confirmed=true. Append
requires independently caller-submitted confirmed=true exact UTF-8 text
(1..5000 scalar characters, <=20000 bytes), no archive/session/draft
selector, no auto replay. Stop body operationId/broadcastId only.
201 new durable mutation, 200 exact already committed result while still
authorized and active for start/append; no reactivation or replay after
stop, expiration or revoke. Exact stop receipt may be replayed by a current
own bearer. Wrong operation/target/content or inactive/missing target
409 generic; wrong owner403, invalid bearer401, expired PublishLive403.
Start/append require active entitlement under exclusive owner lock;
stop uses retained own-read authority even after paid expiry.

One active broadcast per owner, hard stage-only limits 10 retained
broadcasts, 1000 segments and 2MiB exact segment bytes/broadcast, maximum
15 minutes; no undeclared truncation or automated retention/deletion.
Explicit new consent may mark previously expired stream ended before new
start; prior records preserved. Durable owner-scoped sequence and receipt
mutation atomic, exact segment SHA/bytes and no duplicate. No private
archive reads, manuscript links, original/receipt/change modification.
New derived publication tables only visible to exact production-context
app role under owner RLS, not legacy/Alpha, bearer, entry or search worker.
No raw content/query/key/token in runtime logs or aggregate metrics.

Real LIVE remains **not implemented/accepted for public service**. Before
any real use, approve actual consent/UI and session/device binding,
confirmed-line publication semantics and offline/reconnect behavior,
safe reader visibility and revocation/moderation/abuse, public SSE,
live-event export and retention/backup/legal deletion policies. The
private-test data is explicitly excluded from the existing real-account
archive export; no claim complete user LIVE export or legal retention.
Synthetic hard caps are not production sizing. No public activation.
