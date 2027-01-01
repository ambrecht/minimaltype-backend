# Synthetic-only mock entitlement webhook and reconciliation

Standalone disposable **test** executable, not linked to the production
candidate, not a payment provider/Stripe integration, no actual checkout,
price, currency, customer, charge, public listener or payment. No new
production role member or secret, no external infrastructure. Exact
private dynamic IPv4 loopback fixture host minimaltype-mock-billing.invalid,
POST /internal/test/mock-billing/event, application/json <=8192 bytes,
single canonical decimal epoch-second X-Mock-Billing-Timestamp within
±300 seconds and single lowercase64hex X-Mock-Billing-Signature.
HMAC-SHA256 with private test-only independent key over exact
bytes `minimaltype.mock.billing.v1\0` + decimal timestamp + NUL + raw JSON
body; constant-time comparison before decode/storage. No alternate raw
JSON normalization or re-sign semantics beyond same exact body digest.

Strict eventId canonical UUID, opaque fixture-provisioned 32-byte
customerId lowerhex (not an account/owner selector), version1..1e9,
source webhook or authoritative mocked reconcile, state grant/revoke,
UTC-second validUntil for grant (bounded ±31 days of DB time) or null for
revoke. Only synthetic cloud_sync; never choose product/owner/amount from
request. Current DB owner-lock and immutable mapping, exact current
entitlement must match last expected source deadline or reject without
overwriting manual/unrelated grant. Revoke expires but does not delete
entitlement or extend an already expired deadline. Greater version
atomically changes source-bound entitlement and durable event receipt;
lower version recorded ignored/no mutation; same version different event
ID denied. Exact same event ID/body/customer/version replays receipt
without mutation; mismatched payload/customer denied. At most1000
synthetic retained events/customer, no production retention promise.
Separate NOLOGIN mock API/writer only, narrow temporary SCRAM test login
removed after fixture. No original/receipt/state/auth/other entitlement
rights or logs of key/body/customer/text. Exact signed-body hash only in
ledger, no raw signature/secret.

Actual real provider subscription mapping, overlapping entitlement policy,
pricing/cancellation/refunds/reconciliation API, privacy/legal retention,
payment security, public ingress/rate/operational monitoring and owner
approval are independent blocked gates. No real payment or public webhook.
