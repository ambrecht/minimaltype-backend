# Actual private candidate integration harness

Run an exact clean backend worktree on the existing provisioned native lab
toolchain, or pass `--target-stack` for locked GHC 9.10.3:

```sh
scripts/run-production-candidate-lab.sh --expected-commit "$(git rev-parse HEAD)" \\
  --expected-contract-sha db4d0b01111f7042eab50cc54b9abe061ab514e2317d01368b63e8b6e7659791 \\
  -- python3 test/production-candidate-smoke.py
```

This launches the actual packaged executable (not the older test-only entry
server) against a new dynamic isolated SCRAM PostgreSQL cluster on localhost.
Two synthetic preauthorized owners have cloud-sync capability. The explicitly
trusted local child gets only a private 0600 descriptor/report location in
MT_ENTRY_VERIFIER_DESCRIPTOR / MT_ENTRY_VERIFIER_REPORT, via a restricted
environment; no privileged DB credentials. Descriptor kind
synthetic-production-candidate-v1 retains prior entry harness fields and adds
archiveUrl/archiveHost/archiveKeyId/archiveKey. Both endpoints require exact
scope key and virtual Host. No redirects, no public listeners, no real data.
The child is trusted code, not sandboxed. The harness independently verifies
all committed synthetic owner/credential/grant/marker/ticket evidence, exact
original/receipt/state/change hashes and targeted revoked-vs-active bearer
digests. Report uses previous fields plus revokedBearers [digest] and originals
[{ownerId,sessionId,operationId,textSha256}]. Kind production-transport-smoke
or production-candidate-virtual describes the driver, not independent proof
of actual WebAuthn; browser driver evidence is separate. All private fixtures,
roles and listeners are removed on exit. Local stage bind ports are allocated
before process startup; collision fails closed. No activation of Alpha or
public production. See deployment/production/README.md for package/ops.
