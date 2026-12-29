import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

import { applyPage } from "../adapter/sync.ts";

const page = JSON.parse(
  readFileSync(new URL("../fixtures/sync-page.json", import.meta.url), "utf8"),
);
const current = {
  accountId: page.accountId,
  epoch: page.epoch,
  sequence: page.afterSequence,
  cursor: null,
};

test("invalid change records never reach the durable callback", async () => {
  let commits = 0;
  for (const fields of [
    { kind: "unrecognized" },
    { sessionId: "not-a-uuid" },
    { revisionId: 7 },
    { resourceRevision: 1 },
    { resourceRevision: "0" },
    { resourceRevision: "2" },
    { kind: "refined", revisionId: null },
    { revisionId: page.changes[0].sessionId },
    { resourceRevision: "9223372036854775808" },
    { sequence: 1842 },
  ]) {
    const malformed = { ...page, changes: [{ ...page.changes[0], ...fields }] };
    await assert.rejects(
      applyPage(current, malformed, async () => {
        commits += 1;
      }),
    );
  }
  assert.equal(commits, 0);
});

test("page limits and cursor types are checked before durable application", async () => {
  let commits = 0;
  for (const fields of [
    { nextCursor: 123 },
    { nextCursor: "x".repeat(2049) },
    { highWater: 1842 },
    { changes: { length: 0 } },
    { hasMore: "false" },
    { epoch: "bad" },
  ]) {
    await assert.rejects(
      applyPage(current, { ...page, ...fields }, async () => {
        commits += 1;
      }),
    );
  }
  assert.equal(commits, 0);
});

test("the verified page is applied once and input cursor is immutable", async () => {
  let commits = 0;
  const next = await applyPage(current, page, async (changes, cursor) => {
    assert.equal(changes[0].sessionId, page.changes[0].sessionId);
    assert.equal(cursor.sequence, "1842");
    commits += 1;
  });
  assert.equal(next.cursor, page.nextCursor);
  assert.equal(commits, 1);
  assert.equal(current.sequence, "1841");
});

test("future additive fields do not enter the persistence callback", async () => {
  const withAdditions = {
    ...page,
    changes: [{ ...page.changes[0], futureField: true }],
  };
  await applyPage(current, withAdditions, async (changes) => {
    assert.equal(Object.hasOwn(changes[0], "futureField"), false);
  });
});

test("a gap, different owner, frozen-window mismatch or failed durable write cannot advance", async () => {
  const notCalled = async () => {
    assert.fail("must not commit");
  };
  await assert.rejects(
    applyPage(current, { ...page, accountId: page.epoch }, notCalled),
    /sync_context_mismatch/,
  );
  await assert.rejects(
    applyPage({ ...current, windowHighWater: "1844" }, page, notCalled),
    /sync_window_mismatch/,
  );
  await assert.rejects(
    applyPage(
      current,
      {
        ...page,
        highWater: "1843",
        changes: [{ ...page.changes[0], sequence: "1843" }],
      },
      notCalled,
    ),
    /sync_gap_or_duplicate/,
  );
  await assert.rejects(
    applyPage(current, page, async () => {
      throw Error("durability failure");
    }),
    /durability failure/,
  );
  assert.equal(current.sequence, "1841");
});
