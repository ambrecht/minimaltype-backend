/** Atomic device recovery/sync state and generation-scoped managed cloud records. */
import { isCanonicalUuid, isRecord, isSequence } from "./wire-validation.ts";
import { readVerifiedCloudSession, type CloudSession } from "./receipt.ts";
import { applyPage, isOpaqueCursor, type AppliedCursor } from "./sync.ts";
import { verifySnapshotPage, type SnapshotProgress } from "./snapshot.ts";
import {
  result,
  transaction,
  assertActive,
  readBoundedValues,
  type AccountLease,
} from "./idb-database.ts";
type ArchiveState = {
  accountId: string;
  activeGeneration: string | null;
  cursor: AppliedCursor | null;
  retiredGeneration: string | null;
};
type Staging = { accountId: string; generation: string; progress: SnapshotProgress };

function readCursor(value: unknown, owner: string): AppliedCursor {
  if (
    !isRecord(value) ||
    value.accountId !== owner ||
    !isCanonicalUuid(value.epoch) ||
    !isSequence(value.sequence, true) ||
    !isOpaqueCursor(value.cursor)
  )
    throw Error("invalid_cursor");
  const window = value.windowHighWater;
  if (
    window !== undefined &&
    (!isSequence(window, true) || BigInt(window) <= BigInt(value.sequence))
  ) {
    throw Error("invalid_cursor");
  }
  return {
    accountId: owner,
    epoch: value.epoch,
    sequence: value.sequence,
    cursor: value.cursor,
    ...(window === undefined ? {} : { windowHighWater: window }),
  };
}

async function readState(tx: IDBTransaction, owner: string): Promise<ArchiveState> {
  const value = await result<unknown>(tx.objectStore("state").get(owner));
  if (value === undefined)
    return { accountId: owner, activeGeneration: null, cursor: null, retiredGeneration: null };
  if (
    !isRecord(value) ||
    value.accountId !== owner ||
    (value.activeGeneration !== null && !isCanonicalUuid(value.activeGeneration)) ||
    (value.retiredGeneration !== null && !isCanonicalUuid(value.retiredGeneration)) ||
    (value.cursor === null) !== (value.activeGeneration === null)
  )
    throw Error("invalid_state");
  return {
    accountId: owner,
    activeGeneration: value.activeGeneration,
    retiredGeneration: value.retiredGeneration,
    cursor: value.cursor === null ? null : readCursor(value.cursor, owner),
  };
}

function readProgress(value: unknown, owner: string): SnapshotProgress {
  if (
    !isRecord(value) ||
    value.accountId !== owner ||
    !isCanonicalUuid(value.epoch) ||
    !isCanonicalUuid(value.snapshotId) ||
    !isSequence(value.highWater, true) ||
    !isOpaqueCursor(value.nextPage) ||
    !isCanonicalUuid(value.lastSessionId) ||
    typeof value.count !== "number" ||
    !Number.isSafeInteger(value.count) ||
    value.count < 1 ||
    value.count > 50_000
  )
    throw Error("invalid_snapshot_state");
  return {
    accountId: owner,
    epoch: value.epoch,
    snapshotId: value.snapshotId,
    highWater: value.highWater,
    nextPage: value.nextPage,
    lastSessionId: value.lastSessionId,
    count: value.count,
  };
}

async function readStaging(tx: IDBTransaction, owner: string): Promise<Staging | null> {
  const value = await result<unknown>(tx.objectStore("staging").get(owner));
  if (value === undefined) return null;
  if (!isRecord(value) || value.accountId !== owner || !isCanonicalUuid(value.generation)) {
    throw Error("invalid_snapshot_state");
  }
  return {
    accountId: owner,
    generation: value.generation,
    progress: readProgress(value.progress, owner),
  };
}

function sameCursor(left: AppliedCursor, right: AppliedCursor): boolean {
  return (
    left.accountId === right.accountId &&
    left.epoch === right.epoch &&
    left.sequence === right.sequence &&
    left.cursor === right.cursor &&
    left.windowHighWater === right.windowHighWater
  );
}

function sameStaging(left: Staging | null, right: Staging | null): boolean {
  if (left === null || right === null) return left === right;
  return (
    left.generation === right.generation &&
    left.progress.nextPage === right.progress.nextPage &&
    left.progress.count === right.progress.count &&
    left.progress.lastSessionId === right.progress.lastSessionId &&
    left.progress.snapshotId === right.progress.snapshotId &&
    left.progress.epoch === right.progress.epoch &&
    left.progress.highWater === right.progress.highWater
  );
}

export async function recoveryPosition(
  database: IDBDatabase,
  lease: AccountLease,
): Promise<SnapshotProgress | null> {
  return transaction(database, ["active", "staging"], "readonly", async (tx) => {
    await assertActive(tx, lease);
    return (await readStaging(tx, lease.accountId))?.progress ?? null;
  });
}

export async function currentCursor(
  database: IDBDatabase,
  lease: AccountLease,
): Promise<AppliedCursor | null> {
  return transaction(database, ["active", "state"], "readonly", async (tx) => {
    await assertActive(tx, lease);
    return (await readState(tx, lease.accountId)).cursor;
  });
}

/** Validate complete page before starting the write transaction. The first page
 * creates a new generation (even when the server reuses the same snapshot ID).
 * Final activation flips pointer and cursor together; no old/local text removed. */
export async function stageSnapshotPage(
  database: IDBDatabase,
  lease: AccountLease,
  requestedPage: string | null,
  response: unknown,
): Promise<void> {
  const owner = lease.accountId;
  const before = await transaction(
    database,
    ["active", "state", "staging"],
    "readonly",
    async (tx) => {
      await assertActive(tx, lease);
      return { state: await readState(tx, owner), stage: await readStaging(tx, owner) };
    },
  );
  if ((before.stage?.progress.nextPage ?? null) !== requestedPage)
    throw Error("stale_snapshot_page");
  if (before.state.retiredGeneration !== null) throw Error("retired_generation_pending");
  const page = await verifySnapshotPage(owner, before.stage?.progress ?? null, response);
  const generation = before.stage?.generation ?? crypto.randomUUID();
  await transaction(
    database,
    ["active", "state", "staging", "records"],
    "readwrite",
    async (tx) => {
      await assertActive(tx, lease);
      const state = await readState(tx, owner);
      const current = await readStaging(tx, owner);
      if (
        !sameStaging(current, before.stage) ||
        state.activeGeneration !== before.state.activeGeneration ||
        state.retiredGeneration !== null ||
        (state.cursor === null
          ? before.state.cursor !== null
          : before.state.cursor === null || !sameCursor(state.cursor, before.state.cursor))
      ) {
        throw Error("stale_snapshot_page");
      }
      const records = tx.objectStore("records");
      for (const session of page.sessions) await result(records.add({ ...session, generation }));
      const staging = tx.objectStore("staging");
      if (page.continuation.kind === "more") {
        await result(
          staging.put({ accountId: owner, generation, progress: page.continuation.progress }),
        );
      } else {
        await result(
          tx.objectStore("state").put({
            accountId: owner,
            activeGeneration: generation,
            cursor: page.continuation.cursor,
            retiredGeneration: state.activeGeneration,
          }),
        );
        await result(staging.delete(owner));
      }
    },
  );
}

/** Recovery interruption is non-destructive; explicit abandonment retires only
 * the staging generation. Pending local archives and mappings are independent. */
export async function abandonSnapshot(database: IDBDatabase, lease: AccountLease): Promise<void> {
  const owner = lease.accountId;
  await transaction(database, ["active", "state", "staging"], "readwrite", async (tx) => {
    await assertActive(tx, lease);
    const state = await readState(tx, owner);
    const staging = await readStaging(tx, owner);
    if (staging === null) return;
    if (state.retiredGeneration !== null) throw Error("retired_generation_pending");
    await result(tx.objectStore("state").put({ ...state, retiredGeneration: staging.generation }));
    await result(tx.objectStore("staging").delete(owner));
  });
}

function generationRange(owner: string, generation: string, after = ""): IDBKeyRange {
  // UUID keys have fixed length; the final bound includes every canonical ID.
  return IDBKeyRange.bound([owner, generation, after], [owner, generation, "\uffff"], after !== "");
}

/** Only an inactive cloud cache may be cleaned. One bounded batch per call. */
export async function pruneRetiredCloudCache(
  database: IDBDatabase,
  lease: AccountLease,
): Promise<boolean> {
  const owner = lease.accountId;
  return transaction(
    database,
    ["active", "state", "staging", "records"],
    "readwrite",
    async (tx) => {
      await assertActive(tx, lease);
      const state = await readState(tx, owner);
      const retired = state.retiredGeneration;
      if (retired === null) return true;
      if (
        retired === state.activeGeneration ||
        retired === (await readStaging(tx, owner))?.generation
      )
        throw Error("invalid_state");
      const records = tx.objectStore("records");
      const keys = await result(records.getAllKeys(generationRange(owner, retired), 100));
      for (const key of keys) await result(records.delete(key));
      if (keys.length === 100) return false;
      await result(tx.objectStore("state").put({ ...state, retiredGeneration: null }));
      return true;
    },
  );
}

/** Resource verification and fetch precede the atomic records/cursor transaction.
 * Other event kinds remain disabled until their actual server operations exist. */
export async function applyArchiveDelta(
  database: IDBDatabase,
  lease: AccountLease,
  response: unknown,
  fetchOriginal: (sessionId: string) => Promise<unknown>,
): Promise<AppliedCursor> {
  const owner = lease.accountId;
  const before = await transaction(
    database,
    ["active", "state", "staging"],
    "readonly",
    async (tx) => {
      await assertActive(tx, lease);
      if ((await readStaging(tx, owner)) !== null) throw Error("snapshot_in_progress");
      return readState(tx, owner);
    },
  );
  if (before.cursor === null || before.activeGeneration === null) throw Error("snapshot_required");
  const generation = before.activeGeneration;
  const current = before.cursor;
  return applyPage(current, response, async (changes, next) => {
    if (changes.length > 16) throw Error("delta_page_limit");
    const verified: CloudSession[] = [];
    let decodedBytes = 0;
    for (const change of changes) {
      if (change.kind !== "archived") throw Error("unsupported_change");
      const session = await readVerifiedCloudSession(
        owner,
        await fetchOriginal(change.sessionId),
        change.sessionId,
      );
      decodedBytes += new TextEncoder().encode(session.text).length;
      if (decodedBytes > 24 * 1024 * 1024) throw Error("delta_page_limit");
      verified.push(session);
    }
    await transaction(
      database,
      ["active", "state", "staging", "records"],
      "readwrite",
      async (tx) => {
        await assertActive(tx, lease);
        const state = await readState(tx, owner);
        if (
          state.activeGeneration !== generation ||
          state.cursor === null ||
          !sameCursor(state.cursor, current) ||
          (await readStaging(tx, owner)) !== null
        )
          throw Error("stale_delta");
        const records = tx.objectStore("records");
        for (const session of verified) {
          const previous = await result<unknown>(
            records.get([owner, generation, session.sessionId]),
          );
          if (
            previous !== undefined &&
            (!isRecord(previous) ||
              previous.text !== session.text ||
              previous.textSha256 !== session.textSha256 ||
              previous.completedAt !== session.completedAt ||
              previous.startedAt !== session.startedAt)
          )
            throw Error("original_conflict");
          await result(records.put({ ...session, generation }));
        }
        await result(tx.objectStore("state").put({ ...state, cursor: next }));
      },
    );
  });
}

/** Bounded managed-cache reading; local archive remains a separate data source. */
export async function cloudSessions(
  database: IDBDatabase,
  lease: AccountLease,
  afterSessionId = "",
): Promise<CloudSession[]> {
  if (afterSessionId !== "" && !isCanonicalUuid(afterSessionId)) throw Error("invalid_session");
  const owner = lease.accountId;
  const records = await transaction(
    database,
    ["active", "state", "records"],
    "readonly",
    async (tx) => {
      await assertActive(tx, lease);
      const state = await readState(tx, owner);
      if (state.activeGeneration === null) return [];
      const request = tx
        .objectStore("records")
        .openCursor(generationRange(owner, state.activeGeneration, afterSessionId));
      return readBoundedValues(request, (value) => {
        if (!isRecord(value) || typeof value.text !== "string" || value.text.length > 2_000_000) {
          throw Error("invalid_record_size");
        }
        // Three bytes per UTF-16 unit is an upper bound; reserve metadata overhead.
        return value.text.length * 3 + 131_072;
      });
    },
  );
  const verified = await Promise.all(
    records.map((record) => readVerifiedCloudSession(owner, record)),
  );
  // Account may have changed during asynchronous digest calculation.
  await transaction(database, ["active"], "readonly", (tx) => assertActive(tx, lease));
  return verified;
}
