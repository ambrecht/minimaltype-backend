/** Pure page validation; durable cursor writes must occur atomically with resource writes. */

import { isBoundedScalarString, isCanonicalUuid, isRecord, isSequence } from "./wire-validation.ts";

type ChangeKind =
  | "archived"
  | "metadata"
  | "trashed"
  | "restored"
  | "refined"
  | "purged"
  | "linked";

type ChangeIdentity = { sequence: string; sessionId: string };

export type Change = ChangeIdentity &
  (
    | { kind: "archived"; revisionId: null; resourceRevision: "1" }
    | { kind: "refined"; revisionId: string; resourceRevision: string }
    | {
        kind: Exclude<ChangeKind, "archived" | "refined">;
        revisionId: null;
        resourceRevision: string;
      }
  );

export type SyncPage = {
  accountId: string;
  epoch: string;
  highWater: string;
  afterSequence: string;
  nextCursor: string;
  hasMore: boolean;
  changes: Change[];
};

export type AppliedCursor = {
  accountId: string;
  epoch: string;
  sequence: string;
  cursor: string | null;
  windowHighWater?: string;
};

function parseSequence(value: unknown): bigint {
  if (!isSequence(value, true)) throw Error("invalid_sequence");
  return BigInt(value);
}

function isChangeKind(value: unknown): value is ChangeKind {
  return (
    value === "archived" ||
    value === "metadata" ||
    value === "trashed" ||
    value === "restored" ||
    value === "refined" ||
    value === "purged" ||
    value === "linked"
  );
}

export function isOpaqueCursor(value: unknown): value is string {
  return isBoundedScalarString(value, 2048) && value.length > 0;
}

function readChange(value: unknown): Change {
  if (!isRecord(value)) throw Error("invalid_change");
  if (!isSequence(value.sequence, false) || !isSequence(value.resourceRevision, false)) {
    throw Error("invalid_sequence");
  }
  if (!isChangeKind(value.kind) || !isCanonicalUuid(value.sessionId)) {
    throw Error("invalid_change");
  }

  const identity = { sequence: value.sequence, sessionId: value.sessionId };
  if (value.kind === "archived") {
    if (value.resourceRevision !== "1" || value.revisionId !== null) throw Error("invalid_change");
    return { ...identity, kind: "archived", revisionId: null, resourceRevision: "1" };
  }
  if (value.kind === "refined") {
    if (!isCanonicalUuid(value.revisionId)) throw Error("invalid_change");
    return {
      ...identity,
      kind: "refined",
      revisionId: value.revisionId,
      resourceRevision: value.resourceRevision,
    };
  }
  if (value.revisionId !== null) throw Error("invalid_change");
  return {
    ...identity,
    kind: value.kind,
    revisionId: null,
    resourceRevision: value.resourceRevision,
  };
}

function readSyncPage(value: unknown): SyncPage {
  if (!isRecord(value)) throw Error("sync_context_mismatch");
  if (!isCanonicalUuid(value.accountId) || !isCanonicalUuid(value.epoch)) {
    throw Error("sync_context_mismatch");
  }
  if (!isOpaqueCursor(value.nextCursor) || typeof value.hasMore !== "boolean") {
    throw Error("sync_context_mismatch");
  }
  if (!Array.isArray(value.changes) || value.changes.length > 500) {
    throw Error("sync_context_mismatch");
  }
  if (!isSequence(value.afterSequence, true) || !isSequence(value.highWater, true)) {
    throw Error("invalid_sequence");
  }

  return {
    accountId: value.accountId,
    epoch: value.epoch,
    highWater: value.highWater,
    afterSequence: value.afterSequence,
    nextCursor: value.nextCursor,
    hasMore: value.hasMore,
    changes: Array.from(value.changes, readChange),
  };
}

function validateSyncContext(current: AppliedCursor, page: SyncPage): void {
  if (
    page.accountId !== current.accountId ||
    page.epoch !== current.epoch ||
    page.afterSequence !== current.sequence
  ) {
    throw Error("sync_context_mismatch");
  }
  if (current.cursor !== null && !isOpaqueCursor(current.cursor)) {
    throw Error("sync_context_mismatch");
  }
  if (current.windowHighWater !== undefined && current.windowHighWater !== page.highWater) {
    throw Error("sync_window_mismatch");
  }
}

function validateChangeSequence(current: AppliedCursor, page: SyncPage): bigint {
  let sequence = parseSequence(current.sequence);
  const highWater = parseSequence(page.highWater);
  if (highWater < sequence) throw Error("receding_highwater");

  for (const change of page.changes) {
    const nextSequence = parseSequence(change.sequence);
    if (nextSequence !== sequence + 1n || nextSequence > highWater) {
      throw Error("sync_gap_or_duplicate");
    }
    sequence = nextSequence;
  }

  const moreChangesRemain = sequence < highWater;
  if (page.hasMore !== moreChangesRemain || (page.hasMore && page.changes.length === 0)) {
    throw Error("sync_incomplete_page");
  }
  return sequence;
}

function createNextCursor(current: AppliedCursor, page: SyncPage, sequence: bigint): AppliedCursor {
  return {
    accountId: current.accountId,
    epoch: current.epoch,
    sequence: String(sequence),
    cursor: page.nextCursor,
    ...(page.hasMore ? { windowHighWater: page.highWater } : {}),
  };
}

export async function applyPage(
  current: AppliedCursor,
  untrustedPage: unknown,
  atomicApply: (changes: Change[], next: AppliedCursor) => Promise<void>,
): Promise<AppliedCursor> {
  const page = readSyncPage(untrustedPage);
  validateSyncContext(current, page);
  const lastSequence = validateChangeSequence(current, page);
  const next = createNextCursor(current, page, lastSequence);

  // The callback must fetch and verify immutable resources first, then commit
  // all records and the cursor together. A rejection leaves the old cursor.
  await atomicApply(page.changes, next);
  return next;
}
