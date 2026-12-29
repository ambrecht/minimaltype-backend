/** Pure snapshot verification. Client durability and transport are separate. */

import { readVerifiedCloudSession, type CloudSession } from "./receipt.ts";
import { isOpaqueCursor, type AppliedCursor } from "./sync.ts";
import { isCanonicalUuid, isRecord, isSequence } from "./wire-validation.ts";

export type SnapshotProgress = {
  accountId: string;
  epoch: string;
  snapshotId: string;
  highWater: string;
  nextPage: string;
  lastSessionId: string;
  count: number;
};

type SnapshotContinuation =
  | { kind: "more"; progress: SnapshotProgress }
  | { kind: "complete"; cursor: AppliedCursor };

export type VerifiedSnapshotPage = {
  accountId: string;
  epoch: string;
  snapshotId: string;
  highWater: string;
  sessions: CloudSession[];
  continuation: SnapshotContinuation;
};

export async function verifySnapshotPage(
  accountId: string,
  previous: SnapshotProgress | null,
  untrustedPage: unknown,
): Promise<VerifiedSnapshotPage> {
  if (
    !isCanonicalUuid(accountId) ||
    !isRecord(untrustedPage) ||
    untrustedPage.accountId !== accountId
  ) {
    throw Error("snapshot_context_mismatch");
  }
  const { epoch, snapshotId, highWater, nextPage, resumeCursor, sessions } = untrustedPage;
  if (!isCanonicalUuid(epoch) || !isCanonicalUuid(snapshotId) || !isSequence(highWater, true)) {
    throw Error("snapshot_context_mismatch");
  }
  if (
    previous !== null &&
    (previous.accountId !== accountId ||
      previous.epoch !== epoch ||
      previous.snapshotId !== snapshotId ||
      previous.highWater !== highWater)
  ) {
    throw Error("snapshot_context_mismatch");
  }
  if (!Array.isArray(sessions) || sessions.length > 100) throw Error("snapshot_page_limit");
  if (nextPage !== null && (!isOpaqueCursor(nextPage) || resumeCursor !== null))
    throw Error("snapshot_continuation");
  if (nextPage === null && !isOpaqueCursor(resumeCursor)) throw Error("snapshot_continuation");
  if (previous !== null && sessions.length === 0) throw Error("snapshot_incomplete_page");
  if (nextPage !== null && (sessions.length === 0 || nextPage === previous?.nextPage)) {
    throw Error("snapshot_incomplete_page");
  }

  const verifiedSessions: CloudSession[] = [];
  let lastSessionId = previous?.lastSessionId ?? "";
  let decodedBytes = 0;
  for (const resource of sessions) {
    const session = await readVerifiedCloudSession(accountId, resource);
    if (session.sessionId <= lastSessionId) throw Error("snapshot_duplicate_or_unsorted");
    decodedBytes += new TextEncoder().encode(session.text).length;
    if (decodedBytes > 16 * 1024 * 1024) throw Error("snapshot_page_limit");
    lastSessionId = session.sessionId;
    verifiedSessions.push(session);
  }
  const count = (previous?.count ?? 0) + verifiedSessions.length;
  if (count > 50_000) throw Error("snapshot_page_limit");

  let continuation: SnapshotContinuation;
  if (nextPage !== null) {
    continuation = {
      kind: "more",
      progress: { accountId, epoch, snapshotId, highWater, nextPage, lastSessionId, count },
    };
  } else {
    if (!isOpaqueCursor(resumeCursor)) throw Error("snapshot_continuation");
    continuation = {
      kind: "complete",
      cursor: { accountId, epoch, sequence: highWater, cursor: resumeCursor },
    };
  }
  return { accountId, epoch, snapshotId, highWater, sessions: verifiedSessions, continuation };
}
