/** Independent, explicitly queued finalized local archives and verified acknowledgements. */
import { isCanonicalUuid, isRecord } from "./wire-validation.ts";
import {
  adaptVerifiedArchive,
  checkMapping,
  readArchiveRequest,
  validateLocalOperation,
  type ArchiveRequest,
  type CloudMapping,
} from "./receipt.ts";
import {
  result,
  transaction,
  assertActive,
  readBoundedValues,
  type AccountLease,
} from "./idb-database.ts";
export type QueuedArchive = {
  accountId: string;
  operationId: string;
  mapping: CloudMapping;
  pending: ArchiveRequest;
  status: "pending" | "synced";
};
function samePending(left: ArchiveRequest, right: ArchiveRequest): boolean {
  return (
    left.sessionId === right.sessionId &&
    left.operationId === right.operationId &&
    left.schemaVersion === right.schemaVersion &&
    left.text === right.text &&
    left.startedAt === right.startedAt &&
    left.completedAt === right.completedAt
  );
}

function copyMapping(mapping: CloudMapping): CloudMapping {
  return {
    accountId: mapping.accountId,
    archiveLineageId: mapping.archiveLineageId,
    localId: mapping.localId,
    cloudId: mapping.cloudId,
  };
}

function readQueued(value: unknown, owner: string): QueuedArchive {
  if (
    !isRecord(value) ||
    value.accountId !== owner ||
    !isCanonicalUuid(value.operationId) ||
    (value.status !== "pending" && value.status !== "synced")
  )
    throw Error("invalid_outbox");
  const mapping = copyMapping(checkMapping([], value.mapping));
  const pending = readArchiveRequest(value.pending);
  validateLocalOperation(owner, mapping, pending);
  if (pending.operationId !== value.operationId) throw Error("invalid_outbox");
  return {
    accountId: owner,
    operationId: value.operationId,
    mapping,
    pending,
    status: value.status,
  };
}

async function verifyMapping(tx: IDBTransaction, mapping: CloudMapping): Promise<void> {
  const store = tx.objectStore("mapping");
  const localKey = [mapping.accountId, mapping.archiveLineageId, mapping.localId];
  const cloudKey = [mapping.accountId, mapping.cloudId];
  const local = await result<unknown>(store.get(localKey));
  const remote = await result<unknown>(store.index("cloud").get(cloudKey));
  const existing = [local, remote]
    .filter((value) => value !== undefined)
    .map((value) => checkMapping([], value));
  checkMapping(existing, mapping);
  if (local === undefined) await result(store.add(mapping));
}

/** Explicitly called only AFTER independent local archive completion.
 * Stable mapping and operation are committed together; no network dependency. */
export async function enqueueArchivedSession(
  database: IDBDatabase,
  lease: AccountLease,
  mapping: CloudMapping,
  pending: ArchiveRequest,
): Promise<void> {
  validateLocalOperation(lease.accountId, mapping, pending);
  const request = readArchiveRequest(pending);
  const verifiedMapping = copyMapping(mapping);
  return transaction(database, ["active", "mapping", "outbox"], "readwrite", async (tx) => {
    await assertActive(tx, lease);
    await verifyMapping(tx, verifiedMapping);
    const store = tx.objectStore("outbox");
    const previous = await result<unknown>(store.get([lease.accountId, request.operationId]));
    if (previous !== undefined) {
      const queued = readQueued(previous, lease.accountId);
      checkMapping([queued.mapping], mapping);
      if (!samePending(queued.pending, request)) throw Error("operation_conflict");
      return;
    }
    await result(
      store.add({
        accountId: lease.accountId,
        operationId: request.operationId,
        mapping: verifiedMapping,
        pending: request,
        status: "pending",
      } satisfies QueuedArchive),
    );
  });
}

export async function pendingArchives(
  database: IDBDatabase,
  lease: AccountLease,
): Promise<QueuedArchive[]> {
  return transaction(database, ["active", "outbox"], "readonly", async (tx) => {
    await assertActive(tx, lease);
    const request = tx
      .objectStore("outbox")
      .index("pending")
      .openCursor(IDBKeyRange.only([lease.accountId, "pending"]));
    const matches = await readBoundedValues(request, (value) => {
      const queued = readQueued(value, lease.accountId);
      return queued.pending.text.length * 3 + 1024;
    });
    return matches.map((value) => readQueued(value, lease.accountId));
  });
}

/** Caller supplies POST receipt and independent authoritative GET. No token or network
 * is stored here. Verify outside the write transaction, then recheck the account and
 * exact queued request before changing only the durable outbox acknowledgement. */
export async function acknowledgeArchivedSession(
  database: IDBDatabase,
  lease: AccountLease,
  operationId: string,
  receipt: unknown,
  original: unknown,
): Promise<void> {
  const key = [lease.accountId, operationId];
  const queued = await transaction(database, ["active", "outbox"], "readonly", async (tx) => {
    await assertActive(tx, lease);
    return readQueued(await result<unknown>(tx.objectStore("outbox").get(key)), lease.accountId);
  });
  await adaptVerifiedArchive(lease.accountId, queued.mapping, queued.pending, receipt, original);
  await transaction(database, ["active", "outbox"], "readwrite", async (tx) => {
    await assertActive(tx, lease);
    const store = tx.objectStore("outbox");
    const current = readQueued(await result<unknown>(store.get(key)), lease.accountId);
    if (!samePending(current.pending, queued.pending)) throw Error("operation_conflict");
    checkMapping([current.mapping], queued.mapping);
    if (current.status === "pending") await result(store.put({ ...current, status: "synced" }));
  });
}
