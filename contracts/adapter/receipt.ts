/** Pure contract probe. No network, persistence, WRITE mutation, or production integration. */

import {
  hasValidUnicodeScalars,
  isBoundedScalarString,
  isCanonicalInstant,
  isCanonicalUuid,
  isRecord,
  isSequence,
} from "./wire-validation.ts";

export type CloudMapping = {
  accountId: string;
  archiveLineageId: string;
  localId: number;
  cloudId: string;
};

export type ArchiveRequest = {
  sessionId: string;
  operationId: string;
  schemaVersion: 1;
  text: string;
  startedAt: string | null;
  completedAt: string;
};

export type ArchiveReceipt = {
  accountId: string;
  sessionId: string;
  operationId: string;
  schemaVersion: 1;
  textSha256: string;
  completedAt: string;
  originalRevision: "1";
  changeSequence: string;
  result: "archived";
};

type SessionMetadata = {
  title: string | null;
  tags: string[];
  status: "draft" | "in_progress" | "revised" | "final";
};

export type CloudSession = {
  accountId: string;
  sessionId: string;
  schemaVersion: 1;
  text: string;
  textSha256: string;
  startedAt: string | null;
  completedAt: string;
  archivedAt: string;
  lifecycleRevision: string;
  trashedAt: string | null;
  metadata: SessionMetadata;
};

export type FrontendArchiveResult = {
  success: true;
  data: {
    id: number;
    text: string;
    archive_operation_id: string;
    created_at: string;
    word_count: number;
    char_count: number;
    letter_count: number;
    title: string | null;
    tags: string[];
    status: SessionMetadata["status"];
  };
};

export function validOriginal(text: unknown): text is string {
  if (typeof text !== "string" || text.length === 0 || text.length > 2_000_000) {
    return false;
  }
  if (!hasValidUnicodeScalars(text)) return false;
  return new TextEncoder().encode(text).length <= 6_000_000;
}

async function hashOriginal(text: string): Promise<string> {
  const bytes = new TextEncoder().encode(text);
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function isValidCloudMapping(mapping: unknown): mapping is CloudMapping {
  if (!isRecord(mapping)) return false;
  return (
    isCanonicalUuid(mapping.accountId) &&
    isCanonicalUuid(mapping.archiveLineageId) &&
    isCanonicalUuid(mapping.cloudId) &&
    typeof mapping.localId === "number" &&
    Number.isSafeInteger(mapping.localId) &&
    mapping.localId > 0
  );
}

/** Caller must enforce these constraints atomically within a durable IndexedDB transaction. */
export function checkMapping(existing: CloudMapping[], candidate: unknown): CloudMapping {
  if (!isValidCloudMapping(candidate)) throw Error("invalid_mapping");

  for (const row of existing) {
    if (row.accountId !== candidate.accountId) continue;
    const sameLocal =
      row.archiveLineageId === candidate.archiveLineageId && row.localId === candidate.localId;
    const sameCloud = row.cloudId === candidate.cloudId;
    if (sameLocal !== sameCloud) throw Error("mapping_conflict");
  }

  return candidate;
}

function matchesLocalIdentity(
  accountId: string,
  mapping: CloudMapping,
  pending: ArchiveRequest,
): boolean {
  return mapping.accountId === accountId && mapping.cloudId === pending.sessionId;
}

function hasValidSessionTimes(pending: ArchiveRequest): boolean {
  if (!isCanonicalInstant(pending.completedAt)) return false;
  if (pending.startedAt === null) return true;
  return isCanonicalInstant(pending.startedAt) && pending.startedAt <= pending.completedAt;
}

export function validateLocalOperation(
  accountId: string,
  mapping: CloudMapping,
  pending: ArchiveRequest,
): void {
  if (!isValidCloudMapping(mapping)) throw Error("invalid_local_operation");
  if (!matchesLocalIdentity(accountId, mapping, pending)) throw Error("invalid_local_operation");
  if (!isCanonicalUuid(pending.sessionId) || !isCanonicalUuid(pending.operationId)) {
    throw Error("invalid_local_operation");
  }
  if (pending.schemaVersion !== 1 || !hasValidSessionTimes(pending)) {
    throw Error("invalid_local_operation");
  }
  if (!validOriginal(pending.text)) throw Error("invalid_local_operation");
}

/** Copy only supported fields when reloading the durable outbox. */
export function readArchiveRequest(value: unknown): ArchiveRequest {
  if (
    !isRecord(value) ||
    !isCanonicalUuid(value.sessionId) ||
    !isCanonicalUuid(value.operationId) ||
    value.schemaVersion !== 1 ||
    !validOriginal(value.text) ||
    !isCanonicalInstant(value.completedAt) ||
    (value.startedAt !== null &&
      (!isCanonicalInstant(value.startedAt) || value.startedAt > value.completedAt))
  ) {
    throw Error("invalid_local_operation");
  }
  return {
    sessionId: value.sessionId,
    operationId: value.operationId,
    schemaVersion: 1,
    text: value.text,
    startedAt: value.startedAt,
    completedAt: value.completedAt,
  };
}

function validateArchiveReceipt(
  accountId: string,
  pending: ArchiveRequest,
  receipt: unknown,
  expectedDigest: string,
): void {
  if (!isRecord(receipt)) throw Error("receipt_mismatch");
  const matchesIdentity =
    receipt.accountId === accountId &&
    receipt.sessionId === pending.sessionId &&
    receipt.operationId === pending.operationId;
  if (!matchesIdentity) throw Error("receipt_mismatch");

  const confirmsArchive =
    receipt.schemaVersion === 1 &&
    receipt.originalRevision === "1" &&
    receipt.result === "archived";
  if (!confirmsArchive) throw Error("receipt_mismatch");

  if (receipt.completedAt !== pending.completedAt || receipt.textSha256 !== expectedDigest) {
    throw Error("receipt_mismatch");
  }
  if (!isSequence(receipt.changeSequence, false)) throw Error("receipt_mismatch");
}

function isSessionMetadata(value: unknown): value is SessionMetadata {
  if (!isRecord(value)) return false;
  if (value.title !== null && !isBoundedScalarString(value.title, 1000)) return false;
  if (!Array.isArray(value.tags) || value.tags.length > 100) return false;
  if (!value.tags.every((tag: unknown) => isBoundedScalarString(tag, 256))) return false;
  return (
    value.status === "draft" ||
    value.status === "in_progress" ||
    value.status === "revised" ||
    value.status === "final"
  );
}

function readCloudSession(accountId: string, value: unknown): CloudSession {
  if (!isCanonicalUuid(accountId) || !isRecord(value) || value.accountId !== accountId) {
    throw Error("original_mismatch");
  }
  if (
    !isCanonicalUuid(value.sessionId) ||
    value.schemaVersion !== 1 ||
    !validOriginal(value.text)
  ) {
    throw Error("original_mismatch");
  }
  if (typeof value.textSha256 !== "string" || !/^[0-9a-f]{64}$/.test(value.textSha256)) {
    throw Error("original_mismatch");
  }
  if (!isCanonicalInstant(value.completedAt) || !isCanonicalInstant(value.archivedAt)) {
    throw Error("original_mismatch");
  }
  if (
    value.startedAt !== null &&
    (!isCanonicalInstant(value.startedAt) || value.startedAt > value.completedAt)
  ) {
    throw Error("original_mismatch");
  }
  if (
    !isSequence(value.lifecycleRevision, false) ||
    (value.trashedAt !== null && !isCanonicalInstant(value.trashedAt))
  ) {
    throw Error("original_mismatch");
  }
  if (!isSessionMetadata(value.metadata)) throw Error("original_mismatch");

  return {
    accountId,
    sessionId: value.sessionId,
    schemaVersion: 1,
    text: value.text,
    textSha256: value.textSha256,
    startedAt: value.startedAt,
    completedAt: value.completedAt,
    archivedAt: value.archivedAt,
    lifecycleRevision: value.lifecycleRevision,
    trashedAt: value.trashedAt,
    metadata: {
      title: value.metadata.title,
      tags: [...value.metadata.tags],
      status: value.metadata.status,
    },
  };
}

/** For a separately fetched remote record or snapshot; no trust in a returned digest alone. */
export async function readVerifiedCloudSession(
  accountId: string,
  value: unknown,
  expectedSessionId?: string,
): Promise<CloudSession> {
  const session = readCloudSession(accountId, value);
  if (expectedSessionId !== undefined && session.sessionId !== expectedSessionId)
    throw Error("original_mismatch");
  if ((await hashOriginal(session.text)) !== session.textSha256) throw Error("original_mismatch");
  return session;
}

function validateStoredOriginal(
  accountId: string,
  pending: ArchiveRequest,
  original: unknown,
  expectedDigest: string,
): CloudSession {
  const session = readCloudSession(accountId, original);
  if (
    session.sessionId !== pending.sessionId ||
    session.text !== pending.text ||
    session.textSha256 !== expectedDigest
  ) {
    throw Error("original_mismatch");
  }
  if (
    session.completedAt !== pending.completedAt ||
    session.startedAt !== pending.startedAt ||
    session.trashedAt !== null
  ) {
    throw Error("original_mismatch");
  }
  return session;
}

function createFrontendArchiveResult(
  mapping: CloudMapping,
  pending: ArchiveRequest,
  original: CloudSession,
): FrontendArchiveResult {
  const text = original.text;
  const trimmed = text.trim();
  return {
    success: true,
    data: {
      id: mapping.localId,
      text,
      archive_operation_id: pending.operationId,
      created_at: original.completedAt,
      word_count: trimmed ? trimmed.split(/\s+/).length : 0,
      char_count: text.length,
      letter_count: Array.from(text.replace(/\s/g, "")).length,
      title: original.metadata.title,
      tags: [...original.metadata.tags],
      status: original.metadata.status,
    },
  };
}

/** A local adapter result is NOT permission to retire an existing local pending session. */
export async function adaptVerifiedArchive(
  accountId: string,
  mapping: CloudMapping,
  pending: ArchiveRequest,
  receipt: unknown,
  original: unknown,
): Promise<FrontendArchiveResult> {
  validateLocalOperation(accountId, mapping, pending);
  const expectedDigest = await hashOriginal(pending.text);
  validateArchiveReceipt(accountId, pending, receipt, expectedDigest);
  const verifiedOriginal = validateStoredOriginal(accountId, pending, original, expectedDigest);
  return createFrontendArchiveResult(mapping, pending, verifiedOriginal);
}
