# minimalType Genesis — MVP-0

**Priority reset, 29 December 2026.** A self-contained, separately startable
instrument for practical writing and cloud-archive testing takes precedence
over additional research and advanced synchronization. Existing verified work
is retained, not rebuilt. No public release, external deployment, production
data or actual email delivery authorized.

## Historical baseline and current local prototype

- Backend main: BE-F03 `c3886d93229c8189db8851da46f19f8801eb723b`,
  BE-F01, BE-F02 and F03 passed all three exact CI jobs. MVP-001
  `cfb8eff4a0b5b03ccd777cde2c3c5b8cd59265c0` subsequently passed
  all three jobs (52603335409).
  Existing local browser probe verified actual Haskell HTTP, archive receipt,
  independent original, IndexedDB snapshot/delta and device recovery in both
  Chromium and WebKit. It is not the actual product UI.
- Frontend private development branch `genesis/monochrome-instrument`:
  exact HEAD `874ea898eb904389b8afbc625ac10a7c7c70eee0`.
  Local instrument policy blocks the legacy remote service. Actual
  archive completion checks independently persisted receipts. The existing
  portable v1 schema remaps IDs and has no durable cloud lineage; preserve
  historic backup receipts and never upload historical sessions implicitly.
- Actual private product prototype now exercises MVP-002–004 in real Chromium and
  WebKit against the persistent backend; independent receipt/GET, offline retry,
  logout and local persistence verified. Local instance hardening is documented
  in [MVP-001-H](QUALITY_CYCLE_MVP-001-H.md). Portable v1 cloud lineage
  portability and hosted/device release remain separate gates.
- Existing old Production and database remain unchanged.

| Priority | Work package | Actual acceptance gate |
| --- | --- | --- |
| 1 | MVP-001 independent test instance | Local persistent database, ten migrations, minimal roles, genuine login/redeem with synthetic private delivery, explicit test entitlement, bounded listener + readiness, successful stop/restart preserving original and receipt. |
| 2 | MVP-002 secure frontend connection | Exact local test copy, narrow same-origin BFF only to isolated backend, secure host-only HTTP-only cookie and origin/CSRF checks, no credentials in storage, account switching rejected unless explicit, old API paths blocked. |
| 3 | MVP-003 actual archive flow | First typewriter keystroke remains local; Ctrl+S writes local original before optional outbox; independently verified receipt and GET, retry and stable account/lineage identity. No implicit historical upload. |
| 4 | MVP-004 minimal panel | Voluntary login/logout, state/pending count, archive retrieval/open, retry, no prompt or reserved geometry during WRITE. |
| 5 | MVP-005 realism | Network/backend unavailable, browser/process restart, lost reply, repeated identical independent texts, account changes, corrupted reply and preserved local original. Actual browser tests, no mocks as sole evidence. |
| 6 | MVP-006 reproducible prototype | Co-start isolated backend and actual UI, start/config/test login/limitations docs, exact CI and browser scope. Hosting proposal only; ask before external release. |

Defer automatic multi-device synchronization, full snapshot UI, REFINE Cloud,
LIVE, Billing, productive migration and Proof of Writing. Existing verified
delta/snapshot APIs may support a bounded read-only cloud archive list without
activating automatic application of remote records to local WRITE.

Native physical device and production-grade hosted identity/operations remain
separate release gates.
