import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

import { adaptVerifiedArchive, checkMapping, validOriginal } from "../adapter/receipt.ts";

function fixture(name) {
  return JSON.parse(
    readFileSync(new URL("../fixtures/" + name + ".json", import.meta.url), "utf8"),
  );
}

const mapping = fixture("mapping");
const pending = fixture("archive-request");
const receipt = fixture("archive-receipt");
const original = fixture("session");

function adapt(receivedReceipt = receipt, receivedOriginal = original) {
  return adaptVerifiedArchive(
    mapping.accountId,
    mapping,
    pending,
    receivedReceipt,
    receivedOriginal,
  );
}

test("validated original retains exactly the same bytes and local numeric identity", async () => {
  const result = await adapt();
  assert.equal(result.data.id, 42);
  assert.deepEqual(Buffer.from(result.data.text), Buffer.from(pending.text));
  assert.equal(result.data.archive_operation_id, pending.operationId);
});

test("receipt sequence must be a decimal string, never a coerced number or array", async () => {
  for (const changeSequence of [1842, ["1842"], "0", "01", "9223372036854775808"]) {
    await assert.rejects(adapt({ ...receipt, changeSequence }), /receipt_mismatch/);
  }
  await adapt({ ...receipt, changeSequence: "9223372036854775807" });
});

test("original metadata must be valid before entering the frontend DTO", async () => {
  for (const metadata of [
    null,
    {},
    { ...original.metadata, title: 7 },
    { ...original.metadata, tags: [false] },
    { ...original.metadata, status: "unrecognized" },
    { ...original.metadata, tags: ["x".repeat(257)] },
    { ...original.metadata, title: "x".repeat(1001) },
  ]) {
    await assert.rejects(adapt(receipt, { ...original, metadata }), /original_mismatch/);
  }
});

test("original lifecycle fields are validated independently of matching text hashes", async () => {
  for (const change of [
    { archivedAt: "yesterday" },
    { lifecycleRevision: 1 },
    { lifecycleRevision: "0" },
    { lifecycleRevision: "not-a-sequence" },
    { lifecycleRevision: "9223372036854775808" },
    { trashedAt: original.completedAt },
  ]) {
    await assert.rejects(adapt(receipt, { ...original, ...change }), /original_mismatch/);
  }
});

test("reader permits future additive fields without trusting them or changing original text", async () => {
  const result = await adapt({ ...receipt, futureField: true }, { ...original, extra: 7 });
  assert.equal(result.data.text, pending.text);
  assert.equal(Object.hasOwn(result.data, "extra"), false);
});

test("account, operation, SHA and independent GET verification are required", async () => {
  for (const change of [
    { accountId: "00000000-0000-0000-0000-000000000001" },
    { operationId: "00000000-0000-0000-0000-000000000001" },
    { textSha256: "0".repeat(64) },
  ]) {
    await assert.rejects(adapt({ ...receipt, ...change }), /receipt_mismatch/);
  }
  await assert.rejects(
    adapt(receipt, { ...original, text: original.text.trim() }),
    /original_mismatch/,
  );
});

test("same local and cloud mapping are accepted only in the same account/lineage", () => {
  assert.equal(checkMapping([mapping], mapping), mapping);
  assert.throws(() => checkMapping([mapping], { ...mapping, localId: 43 }), /mapping_conflict/);
  assert.throws(
    () => checkMapping([], { ...mapping, accountId: [mapping.accountId] }),
    /invalid_mapping/,
  );
});

test("exact UTF-16 and UTF-8 limits and malformed surrogate checks", () => {
  assert.equal(validOriginal("界".repeat(2_000_000)), true);
  assert.equal(validOriginal("界".repeat(2_000_001)), false);
  assert.equal(validOriginal("🪶".repeat(1_000_000)), true);
  assert.equal(validOriginal("🪶".repeat(1_000_001)), false);
  assert.equal(validOriginal("\ud800"), false);
  assert.equal(validOriginal("\udc00"), false);
  assert.equal(validOriginal(" \r\n\0 "), true);
});
