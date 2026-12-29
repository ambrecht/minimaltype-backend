/** Isolated IndexedDB schema, scoped transactions and account generation guard. */
import { isCanonicalUuid, isRecord } from "./wire-validation.ts";
export type AccountLease = { accountId: string; generation: string };
export function result<T>(request: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(Error("indexeddb_request_failed"));
  });
}

export async function transaction<T>(
  database: IDBDatabase,
  stores: string[],
  mode: IDBTransactionMode,
  work: (transaction: IDBTransaction) => Promise<T>,
): Promise<T> {
  const operation = database.transaction(
    stores,
    mode,
    mode === "readwrite" ? { durability: "strict" } : undefined,
  );
  const completed = new Promise<void>((resolve, reject) => {
    operation.oncomplete = () => resolve();
    operation.onabort = () => reject(Error("indexeddb_transaction_aborted"));
    operation.onerror = () => reject(Error("indexeddb_transaction_failed"));
  });
  // An early abort can occur while awaiting an individual request.
  void completed.catch(() => undefined);
  try {
    const value = await work(operation);
    await completed;
    return value;
  } catch (error) {
    try {
      operation.abort();
    } catch {
      /* Already completed/aborted. */
    }
    await completed.catch(() => undefined);
    throw error;
  }
}

/** Cursor reads keep each managed-cache or outbox page within a conservative
 * byte envelope. The first unreturned record remains the next candidate. */
export async function readBoundedValues(
  request: IDBRequest<IDBCursorWithValue | null>,
  originalWeight: (value: unknown) => number,
): Promise<unknown[]> {
  const values: unknown[] = [];
  let total = 0;
  let cursor = await result(request);
  while (cursor !== null && values.length < 100) {
    const value: unknown = cursor.value;
    const weight = originalWeight(value);
    if (!Number.isSafeInteger(weight) || weight < 0 || weight > 16 * 1024 * 1024) {
      throw Error("invalid_record_size");
    }
    if (total + weight > 16 * 1024 * 1024) break;
    values.push(value);
    total += weight;
    if (values.length < 100) {
      cursor.continue();
      cursor = await result(request);
    }
  }
  return values;
}

function createSchema(database: IDBDatabase): void {
  database.createObjectStore("active");
  const mappings = database.createObjectStore("mapping", {
    keyPath: ["accountId", "archiveLineageId", "localId"],
  });
  mappings.createIndex("cloud", ["accountId", "cloudId"], { unique: true });
  const outbox = database.createObjectStore("outbox", { keyPath: ["accountId", "operationId"] });
  outbox.createIndex("pending", ["accountId", "status"]);
  database.createObjectStore("state", { keyPath: "accountId" });
  database.createObjectStore("staging", { keyPath: "accountId" });
  database.createObjectStore("records", { keyPath: ["accountId", "generation", "sessionId"] });
}

export async function openCloudAdapterLab(databaseName: string): Promise<IDBDatabase> {
  if (!/^minimaltype-cloud-lab-[0-9a-f-]{36}$/.test(databaseName)) throw Error("not_cloud_lab");
  const request = indexedDB.open(databaseName, 1);
  request.onupgradeneeded = () => createSchema(request.result);
  return result(request);
}

function readLease(value: unknown): AccountLease {
  if (!isRecord(value) || !isCanonicalUuid(value.accountId) || !isCanonicalUuid(value.generation)) {
    throw Error("account_changed");
  }
  return { accountId: value.accountId, generation: value.generation };
}

export async function assertActive(
  transaction: IDBTransaction,
  lease: AccountLease,
): Promise<void> {
  const active = readLease(await result<unknown>(transaction.objectStore("active").get("current")));
  if (active.accountId !== lease.accountId || active.generation !== lease.generation)
    throw Error("account_changed");
}

/** Caller must first verify the account through the authorized remote account service.
 * This local generation is a race guard, never a credential or authority. */
export async function selectCloudAccount(
  database: IDBDatabase,
  accountId: string | null,
): Promise<AccountLease | null> {
  if (accountId !== null && !isCanonicalUuid(accountId)) throw Error("invalid_account");
  return transaction(database, ["active"], "readwrite", async (tx) => {
    const store = tx.objectStore("active");
    if (accountId === null) {
      await result(store.delete("current"));
      return null;
    }
    const lease = { accountId, generation: crypto.randomUUID() };
    await result(store.put(lease, "current"));
    return lease;
  });
}
