# Architecture decisions (phase 0)

D-001 ACCEPTED — retain modular Haskell/Servant/Warp/PostgreSQL monolith and Next BFF; local WRITE wholly independent, immutable original exact bytes, identity and entitlement separate. No microservices/new infrastructure required without measured need.

D-002 ACCEPTED — integrate exact lab branch f2720797 history directly into dedicated new branch (six descendants of 33a8a665, five confined files). Bounded real collision-only retry in disposable restore test with verified endpoint/cluster; no runtime difference. Retain all original refs. New CI only adds exact readiness branch to existing native/package conditions; candidate artifact never deployed.

D-003 ACCEPTED — preserve legacy Alpha singleton contract and laboratory identities; new production identity must be explicit, additive and separately testable. Do not remove singleton constraints first. No hosted magic-link/synthetic fallback. Treat BFF key as explicit sensitive trust boundary rather than claiming Haskell verifies WebAuthn. Production ADR pending detailed comparison (TRUST-02/ID-01): verification authority, scoped attestation, key rotation/revocation and incident containment. Do not invent crypto.

D-004 ACCEPTED — owner context transaction-scoped, twice-validated opaque identity, owner predicates plus FORCE RLS, narrow role grants, shared read/exclusive mutation locks, no unrestricted runtime role. Test this boundary against 100 synthetic tenants before changing identity/pool model; RLS trusted GUC not sandbox for compromised runtime. No SQL privilege or migration relaxation.

D-005 ACCEPTED — keep single-slot resource policy until benchmark/gate and new bounded pool design; admission load and real DB health are distinct. Reserve operations/health/test capacity based on isolated measurements; no real server capacity guess or changes.

D-006 ACCEPTED — complete retained own archive read/export independent of paid entitlement, no truncated data; preserve current bounded fail-closed behavior until a genuinely complete large archive exit is designed. No automatic upload of earlier originals, no local data deletion.

D-007 ACCEPTED — release status not ready. Historical and scoped synthetic evidence separate from production acceptance. No real data/security/load/deployment/paid action without explicit approval; hold actual host access gate and work isolated. External recovery key/storage/retention require user/product decision. SLO/RTO/RPO, capacity and latency are targets until measured.

D-008 ACCEPTED (isolated storage only) — [ADR-001](ADR-001-PRODUCTION-IDENTITY.md): split production identity namespace, separate server-only scoped transport authority, preserve Alpha/ordinary lane. Migration012 stores immutable owner/credential/provenance and purpose/binding shapes with no runtime issuance roles or public route. Full BFF compromise still trusted-authority risk, independent verifier compatibility spike and actual WebAuthn/secure recovery/atomic transitions pending. No real migration/release.

D-009 ACCEPTED (isolated onboarding only) — migration013 preauthorized initial verified-result ceremony, actual owner lock, one-use bound grant/ticket, no self-service or runtime/member, fresh marker atomically with credential and actual time rechecked after potential uniqueness waits. NS-23 explicitly measured: ordinary generic lookup sees marked prod token, Alpha rejects. No production runtime until migration014 bidirectional marker-aware SQL lookup/context/revoke and relevant negatives; migration015 discoverable challenge/auth CAS follows. Actual verifier/BFF identity scope remains future separate gate.
