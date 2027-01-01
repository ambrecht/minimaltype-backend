# ADR-006: Disabled immutable ORIGINAL-EXIT v2 (P0 EXIT-10 slice)

**Status:** isolated original-only domain/serialization candidate. No production route, BFF/UI, live deployment, new migration, full account export, mutable lifecycle metadata, REFINE or account data export. Existing `s1` snapshot is intentionally unchanged; EXIT-10 complete export remains FAIL pending broader delivery/acceptance.

## Decision

Do not raise `s1` 50,000-item /64MiB materialized manifest limits. It freezes mutable lifecycle state under exclusive owner lock; changing the limit alone would weaken boundedness and metadata semantics. Instead reuse existing migration004 unique `(owner_id,archive_seq)` index for a separate immutable-original-only, stateless keyset export. Sparse original sequence, frozen high-water/epoch/retained exact count/max, every page exact typed authorized `ExportOwnArchive` shared owner lock, expired paid entitlement not a denial, cursor no rights. Purpose-separated HMAC oe2 continuation/oc2 completion with exact completed count/last seq/partial descriptor leaf+offset/rolling canonical digest/absolute 1h expiry; final count/max and clock/credential/epoch recheck, no sync resume token. New originals after freeze excluded, fresh exit includes. No giant DB manifest, no long transaction across pages, no original mutation by app.

Header-only keyset ≤101 descriptors; choose ≤100 and total raw≤256KiB, exact SQL selected owner/session/sequence/length bounds; large max6MB original validated once in bounded SQL chunks with incremental SHA, strict UTF8 with ≤3-byte carry and UTF16 units, then split raw binary fragments (page base64url, no Unicode loss); active partial descriptor leaf bound. Independent fragment/original hashes, immutable canonical chain, exact final receipt and count. Actual encoded cap512KiB checked before output, smaller than existing hosted response budget but no actual hosted transport claim. O(N) start/end count and TOAST detoast costs separate; transferred/application-memory bound, not unlimited DB-memory/throughput promise. Client must verify all original byte sequences/count/max/chain before marking complete; HMAC authentication is server-only (test verifier knows only its synthetic key), not independent public signature or authorship proof. App original immutability and legitimate owner lock are assumptions; arbitrary privileged same-count replacement/earlier already-completed physical corruption is not fully attested by final recount, client exact hash and future backup/operator threat/epoch purge gates mandatory.

[Private structural schema and exact independent canonical wire/manifest contract](../../contracts/docs/internal-original-exit-v2.md). Local test-only actual serialized bounded NDJSON pages (private synthetic temp, removed), no production endpoint. Machine schema structural and Python verifies semantic int64/offset/base64/hash/HMAC/strict UTF8/UTF16, all bytes/IDs in expected sparse sequence, no trailing pages or early completion. No real data.

## Initial actual local candidate

First full command stopped before DB on test-local Hspec `pending` shadow, fixed only binder (and added structural schema validation). Full actual pinned native rerun PASS exit0,28 typed/0+52/0+400/schema9/ordinary & production100/20repeat/35 restored/hosted/MVP. Actual six preauthorized typed production synthetic owners; direct SQL bulk fixture 50,105 small valid originals plus one domain-legal 6MB UTF8 original (not 50k ordinary user uploads), sparse archive sequences and immutable known timestamps. One real typed append after freeze, paid entitlement explicitly expired before initial/fresh export and denied archive, narrowly temporary synthetic entitlement for appended original then exact expiry restored. Actual initial bearer revoked mid-export, stale context denied, independent same-owner bearer resumes; separate restricted app connections with 4s statement/1s lock/5s idle policy and GUC clear. Actual live donor foreign owner, wrong expected owner, s1/delta cross-purpose, tampered/expired signed continuation, epoch invalidation, removed already-read row before completion, changed active partial bytes and malformed truncated UTF8 rejected. Old s1 safe50k refusal no manifest or truncation, old lifecycle metadata regressions intact; unchanged prior/big original/state fingerprints, exact new append and no giant manifest. Compile-negative raw claims/partial/limits constructors, structural schema checked and actual every page independently verified. No public runtime changes.

| Actual initial frozen/fresh | Originals | Pages | Exact raw bytes | Largest raw/encoded page | Initial page | Continuation/serialization | Independent verifier | Sampled process RSS |
|---|---:|---:|---:|---|---:|---:|---:|---:|
| Frozen | 50,106 | 525 | 7,842,779 | 262,144 /350,639 bytes,100 max fragments | 209.149ms | 14,101.217ms | 13,814.208ms | 56,768KiB |
| Fresh | 50,107 | 525 | 7,842,805 | 262,144 /350,639 bytes,100 max fragments | 183.176ms | 13,967.295ms | 13,143.598ms | 58,608KiB |

Initial full actual candidate source digest5643c13112e75a55d1c9b959166639501050c15c476172edd6d5c247cf860a1a (sorted ten path-NUL-bytes-NUL), no throughput/DB memory/host claim. Peer review no static blocker. Additional range-hardening required before final source delivery: finite PostgreSQL timestamps are not necessarily four-digit RFC3339 years; exact numeric epoch→Rational→UTC (microsecond denominator and roundtrip guard, no float/driver textual parse), astronomical Gregorian year0000–9999 fixed4 digits, otherwise signed6 expanded ISO-style (1 BC=0000,2 BC=-000001), no JS Date/RFC3339 expanded promise. Actual separate guarded owner fixture tests BC/year-zero/+010000/+294276 microseconds, strict structural schema/independent Python descriptor chain and infinity fails closed. Private Unix-socket standalone probe was blocked by sandbox socket restriction; actual finite-year tests run in existing marked lab. Full hardened rerun pending, no gate promotion.

Expanded-year candidate failed correctly: both full normal frozen/fresh >50k exports independently passed, but independent expanded-time verifier detected immutable timestamp mismatch at upper PG range. Fresh private SCRAM synthetic PostgreSQL probe independently showed stored `294276-01-02 ...05.123456` and `294276-01-03 ...05.654321` are exact while `extract(epoch)` rounded to `.123500`/`.654300` after conversion; BC/year0/+10000 exact. No test weakening or push. Correct to numeric individual UTC year/month/day/hour/minute/second fields (second-of-minute retains exact µs), Gregorian component and finite validation plus PostgreSQL BC→astronomical year mapping, exact UTCTime without epoch magnitude conversion. Actual independent formatted stored SQL fixture and two upper-range fractional variants retained; fresh SCRAM-only synthetic probe confirmed year components -2,-1,10000,294276 and exact `5.123456`/`5.654321` second values. Full corrected rerun required.

Owner priority pivot: build actual integrated runnable release candidate now, no further isolated artifact/benchmark expansion. Current original-exit WIP preserved separately; normal >50k full candidate passed, expanded-year precision regression observed, exact decomposed UTC component fix confirmed in standalone marked PG probe, full corrected suite currently running. Not promoted to production-readiness branch until actual corrected gates, no public route or complete-export acceptance. Next runtime integration starts from last exact fully green 029.

### Actual corrected full result and private runtime integration

Corrected WIP exact c32822ec79bba3a29e0ef047b8d4bf344beee207 source completed actual
full pinned native exit0, 52/0 and 28/0 plus schema9, restore/MVP checks.
Frozen: 50,106 originals/525 pages/7,842,779 exact bytes; fresh: 50,107/525/
7,842,805. Maximum raw/encoded values 262,144/350,639 bytes, 100 fragments.
Independent verification 14,394ms frozen /13,703ms fresh; initial pages 196/
244ms, continuation serialization 19,562/19,994ms. Actual distinct expanded
finite PG time fixture matched exact BC/year-zero/+10000/+294276 microseconds;
nonfinite failed closed. Native lab only, no production SLA.

The owner pivot then integrated this unchanged verified algorithm on the
existing actual candidate archive transport GET /api/v2/export/originals with
strict loopback scoped key, production bearer, expected owner and independent
ExportOwnArchive revalidation per page. Exact local 78e19b1fa964448d72cd75a0d79fb02ef3361748
actual 61+/44− combined private HTTP test completed, incl 300KiB Unicode/NUL
fixture split at byte boundaries, every fragment/whole-original digest,
independently reassembled bytes and deterministic descriptor chain, signed
completion structural binding, frozen append excluded/fresh exit included,
live foreign continuation denied and same-owner donor unchanged, completion
not accepted as page. Independent persisted four originals and exact receipt/
state/change checks, role and cluster cleanup. HMAC key not given to the
wire driver. Existing old s1 and v1 remain. Actual BFF download/client and
full account categories not yet complete; exact target/CI package pending.
