import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { verifySnapshotPage } from "../adapter/snapshot.ts";
import { readVerifiedCloudSession } from "../adapter/receipt.ts";

const original = JSON.parse(
  readFileSync(new URL("../fixtures/session.json", import.meta.url), "utf8"),
);
const owner = original.accountId;
const epoch = "efab0003-42a5-43c1-8c3d-288d0264cd6d";
const snapshotId = "ba9785d6-4fd7-41e6-9a9a-faaf06bad002";
const page = {
  accountId: owner,
  epoch,
  snapshotId,
  highWater: "1842",
  nextPage: "opaque",
  resumeCursor: null,
  sessions: [original],
};

test("snapshot validates exact bytes, DTO fields and continuation; accepts trashed originals", async () => {
  const validated = await verifySnapshotPage(owner, null, {
    ...page,
    sessions: [{ ...original, trashedAt: original.completedAt, futureField: true }],
  });
  const session = validated.sessions[0];
  assert.equal(session.text, original.text);
  assert.equal(session.trashedAt, original.completedAt);
  assert.equal(Object.hasOwn(session, "futureField"), false);
  assert.equal(validated.continuation.kind, "more");
  assert.equal(validated.continuation.progress.count, 1);
});

test("snapshot rejects contradictory continuation, foreign ownership, bad digest, and duplicate IDs", async () => {
  for (const change of [
    { nextPage: null, resumeCursor: null },
    { resumeCursor: "invalid-both" },
    { accountId: epoch },
    { sessions: [{ ...original, textSha256: "0".repeat(64) }] },
    { sessions: [original, original] },
    { sessions: [] },
  ])
    await assert.rejects(verifySnapshotPage(owner, null, { ...page, ...change }));
  await assert.rejects(
    readVerifiedCloudSession(owner, { ...original, lifecycleRevision: "0" }),
    /original_mismatch/,
  );
});

test("snapshot verifies stable identity, ordering, and final resume position across pages", async () => {
  const first = await verifySnapshotPage(owner, null, page);
  const progress = first.continuation.progress;
  const finalSession = { ...original, sessionId: "ffffffff-ffff-4fff-8fff-ffffffffffff" };
  const final = { ...page, nextPage: null, resumeCursor: "resume", sessions: [finalSession] };
  await assert.rejects(
    verifySnapshotPage(owner, progress, { ...final, highWater: "1843" }),
    /snapshot_context_mismatch/,
  );
  await assert.rejects(
    verifySnapshotPage(owner, progress, { ...final, sessions: [original] }),
    /snapshot_duplicate_or_unsorted/,
  );
  const validated = await verifySnapshotPage(owner, progress, final);
  assert.deepEqual(validated.continuation, {
    kind: "complete",
    cursor: {
      accountId: owner,
      epoch,
      sequence: "1842",
      cursor: "resume",
    },
  });
});
