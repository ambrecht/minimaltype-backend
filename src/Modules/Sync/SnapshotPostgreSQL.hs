{-# LANGUAGE OverloadedStrings #-}

module Modules.Sync.SnapshotPostgreSQL
  ( recoverSnapshotPage,
    recoverSnapshotPageWithLimit,
    exportSnapshotPageWithLimit,
  )
where

import Control.Monad (unless, when)
import Core.Error
import Core.Types
import qualified Data.Aeson as JSON
import qualified Data.ByteString.Lazy as BL
import Data.Int (Int64)
import qualified Data.Text as T
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (ExportOwnArchive, SynchronizeDevices))
import Modules.Identity.Context
import Modules.Sync.Cursor
import Modules.Sync.PostgreSQL (loadEpochAndClock)
import Modules.Sync.Snapshot
import Modules.Writing.Contract.V1 (sessionValue)
import Modules.Writing.ReadModel (ArchivedSession)
import Modules.Writing.StoredSession (SessionRow, decodeStoredSession)

data Manifest = Manifest
  { manifestId :: UUID,
    manifestEpoch :: UUID,
    manifestHighWater :: Int64,
    manifestExpires :: Int64,
    manifestCount :: Int64
  }

-- Snapshot creation writes only transient manifest rows. Later page reads
-- share the owner lock and do not hold a transaction across HTTP requests.
recoverSnapshotPage ::
  Connection ->
  AccountContext ->
  AccountId ->
  CursorSecret ->
  Maybe T.Text ->
  IO (Either DomainError SnapshotPage)
recoverSnapshotPage = recoverSnapshotPageWithLimit maximumPageBytes

-- The hosted BFF imposes a smaller platform transport budget than the laboratory.
-- Keep the same immutable manifest and continuation semantics.
recoverSnapshotPageWithLimit :: Int64 -> Connection -> AccountContext -> AccountId -> CursorSecret -> Maybe T.Text -> IO (Either DomainError SnapshotPage)
recoverSnapshotPageWithLimit = readSnapshotPageWithCapability SynchronizeDevices

-- Retained originals can be exported by their authenticated owner even after
-- the upload/synchronization entitlement ends. Page tokens convey no rights.
exportSnapshotPageWithLimit ::
  Int64 ->
  Connection ->
  AccountContext ->
  AccountId ->
  CursorSecret ->
  Maybe T.Text ->
  IO (Either DomainError SnapshotPage)
exportSnapshotPageWithLimit = readSnapshotPageWithCapability ExportOwnArchive

readSnapshotPageWithCapability ::
  Capability ->
  Int64 ->
  Connection ->
  AccountContext ->
  AccountId ->
  CursorSecret ->
  Maybe T.Text ->
  IO (Either DomainError SnapshotPage)
readSnapshotPageWithCapability capability maxPageBytes connection context expected secret presented = asResult $
  withAuthorizedAccount connection context expected capability lockMode $
    \transactionConnection owner currentSequence -> do
      (epoch, now) <- loadEpochAndClock transactionConnection owner
      (manifest, ordinal) <- case presented of
        Nothing -> do
          created <- obtainManifest transactionConnection owner epoch now currentSequence
          pure (created, 0)
        Just token -> resumeManifest transactionConnection expected epoch now currentSequence secret token
      (sessions, nextOrdinal) <- loadBoundedPage maxPageBytes transactionConnection expected manifest ordinal
      when (nextOrdinal == manifestCount manifest) $
        verifyCompleteManifest transactionConnection owner manifest
      continuation <- either reject pure (buildContinuation secret expected manifest nextOrdinal)
      pure (SnapshotPage expected epoch (manifestHighWater manifest) (manifestId manifest) sessions continuation)
  where
    lockMode = maybe ExclusiveWrite (const SharedRead) presented

-- A repeated initial request for the same committed epoch/high-water may reuse
-- a valid immutable manifest. Distinct active versions are bounded per owner.
obtainManifest :: Connection -> UUID -> UUID -> Int64 -> Int64 -> IO Manifest
obtainManifest connection owner epoch now currentSequence = do
  pruneExpiredManifests connection owner
  existing <-
    query
      connection
      "SELECT snapshot_id, epoch, high_water, floor(extract(epoch FROM expires_at))::bigint, item_count \
      \FROM genesis.sync_snapshots \
      \WHERE owner_id = ? AND epoch = ? AND high_water = ? \
      \  AND item_count IS NOT NULL AND expires_at > clock_timestamp() \
      \ORDER BY created_at DESC, snapshot_id LIMIT 1"
      (owner, epoch, currentSequence)
  case existing of
    [row] -> checkedManifest row
    [] -> createManifest connection owner epoch now currentSequence
    _ -> reject UnexpectedStorage

-- Expiry cleanup cannot touch an original; RLS enforces owner scope.
-- Explicit small batch avoids large cleanup work during recovery admission.
pruneExpiredManifests :: Connection -> UUID -> IO ()
pruneExpiredManifests connection owner = do
  _ <-
    execute
      connection
      "DELETE FROM genesis.sync_snapshots WHERE owner_id = ? AND snapshot_id IN ( \
      \ SELECT snapshot_id FROM genesis.sync_snapshots \
      \ WHERE owner_id = ? AND expires_at <= clock_timestamp() \
      \ ORDER BY expires_at, snapshot_id LIMIT 1)"
      (owner, owner)
  pure ()

createManifest :: Connection -> UUID -> UUID -> Int64 -> Int64 -> IO Manifest
createManifest connection owner epoch now currentSequence = do
  active <-
    query
      connection
      "SELECT count(*) FROM (SELECT 1 FROM genesis.sync_snapshots \
      \ WHERE owner_id = ? AND expires_at > clock_timestamp() LIMIT 4) AS active"
      (Only owner) ::
      IO [Only Int64]
  case active of
    [Only count] | count < 4 -> pure ()
    _ -> reject UnexpectedStorage
  count <- validateManifestCapacity connection owner
  when (now <= 0 || now > maxBound - snapshotLifetime - resumeLifetime) (reject UnexpectedStorage)
  let expiration = now + snapshotLifetime
  rows <-
    query
      connection
      "INSERT INTO genesis.sync_snapshots(owner_id, snapshot_id, epoch, high_water, expires_at, item_count) \
      \VALUES (?, gen_random_uuid(), ?, ?, to_timestamp(?), ?) RETURNING snapshot_id"
      (owner, epoch, currentSequence, expiration, count) ::
      IO [Only UUID]
  identifier <- case rows of
    [Only value] -> pure value
    _ -> reject UnexpectedStorage
  inserted <- insertManifestItems connection owner identifier
  unless (inserted == count) (reject UnexpectedStorage)
  pure (Manifest identifier epoch currentSequence expiration count)

-- Preflight under the same exclusive owner lock. Read no original bytes.
-- Missing state, invalid metadata or oversized manifests cannot be truncated.
validateManifestCapacity :: Connection -> UUID -> IO Int64
validateManifestCapacity connection owner = do
  sizes <-
    query
      connection
      "WITH candidate AS MATERIALIZED ( \
      \ SELECT original.session_id, state.revision, state.metadata_version, state.title, state.tags, state.status \
      \ FROM genesis.originals AS original \
      \ LEFT JOIN genesis.session_state AS state USING (owner_id, session_id) \
      \ WHERE original.owner_id = ? ORDER BY original.session_id LIMIT ? \
      \) SELECT count(*), count(*) FILTER (WHERE revision IS NULL OR metadata_version <> 1 \
      \ OR cardinality(tags) > 100 OR EXISTS (SELECT 1 FROM unnest(tags) AS tag WHERE tag IS NULL OR char_length(tag) > 256)), \
      \ COALESCE(sum(1024 + 6 * (COALESCE(char_length(title),0) + COALESCE((SELECT sum(char_length(tag)+3) FROM unnest(tags) AS tag),0))),0)::bigint \
      \FROM candidate"
      (owner, maximumSnapshotSessions + 1) ::
      IO [(Int64, Int64, Int64)]
  case sizes of
    [(count, invalid, bytes)]
      | invalid /= 0 -> reject UnexpectedStorage
      | count > maximumSnapshotSessions || bytes > manifestByteLimit -> reject SnapshotTooLarge
      | otherwise -> pure count
    _ -> reject UnexpectedStorage

insertManifestItems :: Connection -> UUID -> UUID -> IO Int64
insertManifestItems connection owner identifier =
  execute
    connection
    "INSERT INTO genesis.sync_snapshot_items(owner_id, snapshot_id, ordinal, session_id, state_at_snapshot) \
    \SELECT original.owner_id, ?, row_number() OVER (ORDER BY original.session_id)-1, original.session_id, \
    \ jsonb_build_object('revision', state.revision, 'trashed_at', state.trashed_at, 'title', state.title, \
    \  'tags', state.tags, 'status', state.status, 'metadata_version', state.metadata_version, \
    \  'digest', encode(original.original_sha256, 'hex')) \
    \FROM genesis.originals AS original JOIN genesis.session_state AS state USING (owner_id, session_id) \
    \WHERE original.owner_id = ?"
    (identifier, owner)

checkedManifest :: (UUID, UUID, Int64, Int64, Int64) -> IO Manifest
checkedManifest (identifier, epoch, highWater, expires, count)
  | highWater < 0 || expires <= 0 || count < 0 || count > maximumSnapshotSessions = reject UnexpectedStorage
  | otherwise = pure (Manifest identifier epoch highWater expires count)

resumeManifest ::
  Connection ->
  AccountId ->
  UUID ->
  Int64 ->
  Int64 ->
  CursorSecret ->
  T.Text ->
  IO (Manifest, Int64)
resumeManifest connection expected epoch now currentSequence secret token = do
  claims <- either reject pure (decodeSnapshotPage secret now token)
  unless (snapshotOwner claims == expected && snapshotEpoch claims == epoch) (reject CursorExpired)
  rows <-
    query
      connection
      "SELECT snapshot_id, epoch, high_water, floor(extract(epoch FROM expires_at))::bigint, item_count \
      \FROM genesis.sync_snapshots \
      \WHERE owner_id = ? AND snapshot_id = ? AND item_count IS NOT NULL AND expires_at > clock_timestamp()"
      (accountUUID expected, snapshotIdentity claims)
  manifest <- case rows of
    [row] -> checkedManifest row
    _ -> reject CursorExpired
  let ordinal = snapshotOrdinal claims
  unless (manifestEpoch manifest == epoch && manifestExpires manifest == snapshotExpires claims) (reject CursorExpired)
  when (manifestHighWater manifest > currentSequence || ordinal >= manifestCount manifest) (reject CursorExpired)
  pure (manifest, ordinal)

-- One record at a time; the next ordinal advances only for a complete record.
-- Allow 8 KiB for the response envelope and separators; each record's exact
-- JSON byte length is measured. A max-size legal original fits in one page.
loadBoundedPage :: Int64 -> Connection -> AccountId -> Manifest -> Int64 -> IO ([ArchivedSession], Int64)
loadBoundedPage maxPageBytes connection owner manifest firstOrdinal =
  collect firstOrdinal (min maximumPageBytes maxPageBytes - 8192) 0 []
  where
    collect ordinal remaining count sessions
      | ordinal == manifestCount manifest || count == maximumPageSessions =
          pure (reverse sessions, ordinal)
      | otherwise = do
          session <- loadManifestOriginal connection owner manifest ordinal
          let bytes = BL.length (JSON.encode (sessionValue session)) + 1
          if bytes > remaining
            then if null sessions then reject SnapshotTooLarge else pure (reverse sessions, ordinal)
            else collect (ordinal + 1) (remaining - bytes) (count + 1) (session : sessions)

-- Frozen state is read alongside immutable bytes; a manifest/original digest
-- mismatch or missing item is a storage error, never a skipped entry.
loadManifestOriginal :: Connection -> AccountId -> Manifest -> Int64 -> IO ArchivedSession
loadManifestOriginal connection owner manifest ordinal = do
  let ownerUuid = accountUUID owner
  identifiers <-
    query
      connection
      "SELECT session_id FROM genesis.sync_snapshot_items \
      \WHERE owner_id = ? AND snapshot_id = ? AND ordinal = ?"
      (ownerUuid, manifestId manifest, ordinal) ::
      IO [Only UUID]
  identifier <- case identifiers of
    [Only value] -> pure value
    _ -> reject UnexpectedStorage
  session <- maybe (reject UnexpectedStorage) pure (mkSessionId (UUID.toText identifier))
  rows <-
    query
      connection
      "SELECT original.schema_version, original.original_utf8, \
      \ encode(original.original_sha256, 'hex'), original.utf16_units, \
      \ original.started_at, original.completed_at, original.archived_at, \
      \ frozen.revision, frozen.trashed_at, frozen.title, frozen.tags, frozen.status, frozen.metadata_version \
      \FROM genesis.sync_snapshot_items AS item \
      \JOIN genesis.originals AS original ON original.owner_id=item.owner_id AND original.session_id=item.session_id \
      \CROSS JOIN LATERAL jsonb_to_record(item.state_at_snapshot) AS frozen( \
      \ revision bigint, trashed_at timestamptz, title text, tags text[], status text, metadata_version integer, digest text) \
      \WHERE item.owner_id = ? AND item.snapshot_id = ? AND item.ordinal = ? AND item.session_id = ? \
      \ AND jsonb_exists_all(item.state_at_snapshot, ARRAY['revision','trashed_at','title','tags','status','metadata_version','digest']) \
      \ AND jsonb_typeof(item.state_at_snapshot->'revision') = 'number' \
      \ AND jsonb_typeof(item.state_at_snapshot->'metadata_version') = 'number' \
      \ AND jsonb_typeof(item.state_at_snapshot->'tags') = 'array' \
      \ AND jsonb_typeof(item.state_at_snapshot->'status') = 'string' \
      \ AND jsonb_typeof(item.state_at_snapshot->'digest') = 'string' \
      \ AND jsonb_typeof(item.state_at_snapshot->'title') IN ('string','null') \
      \ AND jsonb_typeof(item.state_at_snapshot->'trashed_at') IN ('string','null') \
      \ AND (SELECT count(*) FROM jsonb_object_keys(item.state_at_snapshot)) = 7 \
      \ AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(item.state_at_snapshot->'tags') AS tag \
      \                 WHERE jsonb_typeof(tag) <> 'string') \
      \ AND frozen.digest = encode(original.original_sha256, 'hex') \
      \ AND NOT EXISTS (SELECT 1 FROM genesis.purged_sessions AS purged \
      \                  WHERE purged.owner_id=item.owner_id AND purged.session_id=item.session_id)"
      (ownerUuid, manifestId manifest, ordinal, identifier) ::
      IO [SessionRow]
  case rows of
    [row] -> decodeStoredSession owner session row
    _ -> reject UnexpectedStorage

-- Verify that the persisted manifest remains complete before returning its
-- resume point. Primary key gives unique ordinals; count and bounds detect
-- missing or extra entries, including damage to an already-read page.
verifyCompleteManifest :: Connection -> UUID -> Manifest -> IO ()
verifyCompleteManifest connection owner manifest = do
  summaries <-
    query
      connection
      "SELECT count(*), min(ordinal), max(ordinal) FROM ( \
      \ SELECT ordinal FROM genesis.sync_snapshot_items \
      \ WHERE owner_id = ? AND snapshot_id = ? ORDER BY ordinal LIMIT ? \
      \) AS bounded_items"
      (owner, manifestId manifest, maximumSnapshotSessions + 1) ::
      IO [(Int64, Maybe Int64, Maybe Int64)]
  let count = manifestCount manifest
      expected = if count == 0 then (0, Nothing, Nothing) else (count, Just 0, Just (count - 1))
  unless (summaries == [expected]) (reject UnexpectedStorage)

buildContinuation :: CursorSecret -> AccountId -> Manifest -> Int64 -> Either DomainError SnapshotContinuation
buildContinuation secret owner manifest ordinal
  | ordinal == manifestCount manifest = do
      claims <-
        maybe
          (Left UnexpectedStorage)
          Right
          ( mkCursorClaims
              owner
              (manifestEpoch manifest)
              (manifestHighWater manifest)
              Nothing
              (manifestExpires manifest - snapshotLifetime + resumeLifetime)
          )
      pure (SnapshotComplete (encodeCursor secret claims))
  | otherwise = do
      claims <-
        maybe
          (Left UnexpectedStorage)
          Right
          (mkSnapshotPageClaims owner (manifestEpoch manifest) (manifestId manifest) ordinal (manifestExpires manifest))
      pure (MoreSnapshotPages (encodeSnapshotPage secret claims))

resumeLifetime :: Int64
resumeLifetime = 30 * 24 * 60 * 60
