{-# LANGUAGE OverloadedStrings #-}

-- Actual private owner account archive artifact. Explicit categories only;
-- no generic table export, token/credential/key/ceremony, search/projection,
-- snapshot cache, tombstone or legacy mapping data. One RR read-only
-- transaction; separate fresh authorization before releasing the file.
module Modules.Sync.AccountExportPostgreSQL
  ( createAccountExport,
  )
where

import Control.Exception (bracket)
import Control.Monad (unless, when)
import Core.Error
import Core.Types
import qualified Crypto.Hash as Hash
import qualified Data.Aeson as JSON
import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as BL
import Data.IORef
import Data.Int (Int64)
import qualified Data.Map.Strict as Map
import qualified Data.Text as T
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Data.Word (Word64)
import Database.PostgreSQL.Simple
import GHC.Clock (getMonotonicTimeNSec)
import Infrastructure.DB.Transaction
import Modules.Identity.Context (AccountContext)
import Modules.Sync.OriginalExit (digestHex)
import System.IO (Handle, hClose, hFlush, openBinaryTempFile)

maximumBytes, maximumRecords :: Int64
maximumBytes = 64 * 1024 * 1024
maximumRecords = 1000000

maximumDurationNanos :: Word64
maximumDurationNanos = 60 * 1000000000

data WriterState = WriterState !Int64 !Int64 !(Map.Map T.Text Int64) !(Hash.Context Hash.SHA256)

data Writer = Writer Handle Word64 (IORef WriterState)

-- The caller owns a fresh 0700 directory across the WAI response callback.
-- openBinaryTempFile makes an exclusive 0600 file. No path is returned until
-- all bounds, footer, transaction close and fresh bearer/epoch check succeed.
createAccountExport :: FilePath -> Connection -> AccountContext -> AccountId -> IO (Either DomainError FilePath)
createAccountExport directory connection context expected = asResult $ do
  started <- getMonotonicTimeNSec
  (epoch, sequenceNumber, path) <- withAuthorizedArchiveSnapshot connection context expected $ \active owner frozenEpoch frozenSequence ->
    bracket (openBinaryTempFile directory "account.ndjson") (hClose . snd) $ \(file, handle) -> do
      state <- newIORef (WriterState 0 0 Map.empty Hash.hashInit)
      let writer = Writer handle started state
      boundedSnapshot active owner
      writeRecord writer "header" $
        JSON.object
          [ "type" JSON..= ("header" :: T.Text),
            "schemaVersion" JSON..= (1 :: Int),
            "accountId" JSON..= UUID.toText owner,
            "epoch" JSON..= UUID.toText frozenEpoch,
            "highWater" JSON..= show frozenSequence,
            "timestampEncoding" JSON..= ("UTC-microseconds-with-era" :: String)
          ]
      mapM_ (\(category, statement) -> streamCategory writer active owner category statement) categories
      completeWriter writer owner frozenEpoch frozenSequence
      hFlush handle
      checkDeadline started
      pure file
  checkDeadline started
  recheckArchiveSnapshot connection context expected epoch sequenceNumber
  checkDeadline started
  pure path

checkDeadline :: Word64 -> IO ()
checkDeadline start = do
  now <- getMonotonicTimeNSec
  when (now < start || now - start > maximumDurationNanos) (reject UnexpectedStorage)

-- Bound potentially arbitrary JSON/tags and ensure exact finite timestamp
-- output; no truncation. Large but legal snapshots get an explicit 413.
boundedSnapshot :: Connection -> UUID -> IO ()
boundedSnapshot connection owner = do
  state <- query connection "SELECT NOT EXISTS(SELECT 1 FROM genesis.session_state WHERE owner_id=? AND (octet_length(convert_to(extensions::text,'UTF8'))>65536 OR octet_length(convert_to(to_jsonb(tags)::text,'UTF8'))>65536 OR (trashed_at IS NOT NULL AND NOT isfinite(trashed_at))))" (Only owner) :: IO [Only Bool]
  originals <- query connection "SELECT NOT EXISTS(SELECT 1 FROM genesis.originals WHERE owner_id=? AND ((started_at IS NOT NULL AND NOT isfinite(started_at)) OR NOT isfinite(completed_at) OR NOT isfinite(archived_at)))" (Only owner) :: IO [Only Bool]
  revisions <- query connection "SELECT NOT EXISTS(SELECT 1 FROM genesis.refine_revisions WHERE owner_id=? AND NOT isfinite(created_at))" (Only owner) :: IO [Only Bool]
  receipts <- query connection "SELECT NOT EXISTS(SELECT 1 FROM genesis.operation_receipts WHERE owner_id=? AND (NOT isfinite(committed_at) OR octet_length(convert_to(kind,'UTF8'))>65536 OR octet_length(convert_to(receipt::text,'UTF8'))>65536))" (Only owner) :: IO [Only Bool]
  links <- query connection "SELECT NOT EXISTS(SELECT 1 FROM genesis.session_links WHERE owner_id=? AND octet_length(convert_to(kind,'UTF8'))>65536)" (Only owner) :: IO [Only Bool]
  changes <- query connection "SELECT NOT EXISTS(SELECT 1 FROM genesis.changes WHERE owner_id=? AND NOT isfinite(created_at))" (Only owner) :: IO [Only Bool]
  accounts <- query connection "SELECT NOT EXISTS(SELECT 1 FROM genesis.accounts WHERE owner_id=? AND NOT isfinite(created_at))" (Only owner) :: IO [Only Bool]
  entitlements <- query connection "SELECT NOT EXISTS(SELECT 1 FROM genesis.entitlements WHERE owner_id=? AND NOT isfinite(valid_until))" (Only owner) :: IO [Only Bool]
  unless (all (== [Only True]) [state, originals, revisions, receipts, links, changes, accounts, entitlements]) (reject SnapshotTooLarge)

writeRecord :: Writer -> T.Text -> JSON.Value -> IO ()
writeRecord (Writer handle started stateRef) category value = do
  checkDeadline started
  WriterState used records counts digest <- readIORef stateRef
  let bytes = BL.toStrict (JSON.encode value) <> "\n"
      nextBytes = used + fromIntegral (B.length bytes)
  when (nextBytes > maximumBytes || records >= maximumRecords) (reject SnapshotTooLarge)
  B.hPut handle bytes
  let nextCounts = Map.insertWith (+) category 1 counts
      nextDigest = Hash.hashUpdate digest bytes
  writeIORef stateRef (WriterState nextBytes (records + 1) nextCounts nextDigest)
  checkDeadline started

completeWriter :: Writer -> UUID -> UUID -> Int64 -> IO ()
completeWriter (Writer handle started stateRef) owner epoch sequenceNumber = do
  WriterState used records counts digest <- readIORef stateRef
  let checksum = BA.convert (Hash.hashFinalize digest :: Hash.Digest Hash.SHA256) :: B.ByteString
      footer =
        BL.toStrict
          ( JSON.encode
              ( JSON.object
                  [ "type" JSON..= ("completion" :: T.Text),
                    "schemaVersion" JSON..= (1 :: Int),
                    "accountId" JSON..= UUID.toText owner,
                    "epoch" JSON..= UUID.toText epoch,
                    "highWater" JSON..= show sequenceNumber,
                    "recordCount" JSON..= show records,
                    "precedingBytes" JSON..= show used,
                    "counts" JSON..= counts,
                    "sha256" JSON..= digestHex checksum
                  ]
              )
          )
          <> "\n"
  when (used + fromIntegral (B.length footer) > maximumBytes) (reject SnapshotTooLarge)
  B.hPut handle footer
  checkDeadline started

-- A bounded SQL cursor in the *same* snapshot. No OFFSET, no persistent
-- server cursor between calls, no membership or privileges added. Fetch at
-- most 16 rows including <=128KiB original/revision binary fragments.
streamCategory :: Writer -> Connection -> UUID -> T.Text -> Query -> IO ()
streamCategory writer@(Writer _ started _) connection owner category statement = do
  checkDeadline started
  _ <- execute connection ("DECLARE account_export_rows NO SCROLL CURSOR FOR " <> statement) (Only owner)
  let loop = do
        checkDeadline started
        rows <- query_ connection "FETCH FORWARD 16 FROM account_export_rows" :: IO [Only JSON.Value]
        checkDeadline started
        unless (length rows <= 16) (reject UnexpectedStorage)
        mapM_ (\(Only value) -> writeRecord writer category value) rows
        unless (length rows < 16) loop
  loop
  _ <- execute_ connection "CLOSE account_export_rows"
  pure ()

-- Static, explicit field allowlists. Full raw bytes are never converted to
-- PostgreSQL text: binary fragments support NUL and Unicode boundaries.
-- Timestamp formatting is exact microseconds plus explicit AD/BC era, not
-- JS Date/RFC3339 expanded-year assumptions. Owner predicates + FORCE RLS.
categories :: [(T.Text, Query)]
categories =
  [ ("account", "SELECT jsonb_build_object('type','account','accountId',owner_id,'state',state,'createdAt',to_char(created_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\" AD'),'epoch',sync_epoch,'highWater',sync_seq::text) FROM genesis.accounts WHERE owner_id=?"),
    ("entitlement", "SELECT jsonb_build_object('type','entitlement','entitlement',entitlement,'validUntil',to_char(valid_until AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\" AD')) FROM genesis.entitlements WHERE owner_id=? ORDER BY entitlement"),
    ("originalFragment", "SELECT jsonb_build_object('type','originalFragment','sessionId',o.session_id,'schemaVersion',o.schema_version,'archiveSequence',o.archive_seq::text,'byteLength',octet_length(o.original_utf8)::text,'utf16Units',o.utf16_units,'textSha256',encode(o.original_sha256,'hex'),'startedAt',to_char(o.started_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\" AD'),'completedAt',to_char(o.completed_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\" AD'),'archivedAt',to_char(o.archived_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\" AD'),'offset',f.position::text,'bytesBase64Url',rtrim(translate(replace(encode(f.bytes,'base64'),chr(10),''),'+/','-_'),'='),'fragmentSha256',encode(sha256(f.bytes),'hex')) FROM genesis.originals o CROSS JOIN LATERAL (SELECT position,substring(o.original_utf8 FROM position+1 FOR 131072) bytes FROM generate_series(0,octet_length(o.original_utf8)-1,131072) position) f WHERE o.owner_id=? ORDER BY o.archive_seq,f.position"),
    ("sessionState", "SELECT jsonb_build_object('type','sessionState','sessionId',session_id,'revision',revision::text,'trashedAt',to_char(trashed_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\" AD'),'title',title,'tags',tags,'status',status,'metadataVersion',metadata_version,'extensions',extensions) FROM genesis.session_state WHERE owner_id=? ORDER BY session_id"),
    ("refineFragment", "SELECT jsonb_build_object('type','refineFragment','sessionId',r.session_id,'revisionId',r.revision_id,'parentRevisionId',r.parent_revision_id,'byteLength',octet_length(r.body_utf8)::text,'utf16Units',r.utf16_units,'textSha256',encode(r.body_sha256,'hex'),'createdAt',to_char(r.created_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\" AD'),'offset',f.position::text,'bytesBase64Url',rtrim(translate(replace(encode(f.bytes,'base64'),chr(10),''),'+/','-_'),'='),'fragmentSha256',encode(sha256(f.bytes),'hex')) FROM genesis.refine_revisions r CROSS JOIN LATERAL (SELECT position,substring(r.body_utf8 FROM position+1 FOR 131072) bytes FROM generate_series(0,greatest(0,octet_length(r.body_utf8)-1),131072) position) f WHERE r.owner_id=? ORDER BY r.session_id,r.revision_id,f.position"),
    ("sessionLink", "SELECT jsonb_build_object('type','sessionLink','sourceId',source_id,'targetId',target_id,'kind',kind) FROM genesis.session_links WHERE owner_id=? ORDER BY source_id,target_id,kind"),
    ("receipt", "SELECT jsonb_build_object('type','receipt','operationId',operation_id,'sessionId',session_id,'kind',kind,'changeSequence',change_seq::text,'committedAt',to_char(committed_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\" AD'),'textSha256',receipt->>'textSha256','originalRevision',receipt->>'originalRevision','result',receipt->>'result','schemaVersion',receipt->>'schemaVersion','completedAt',receipt->>'completedAt') FROM genesis.operation_receipts WHERE owner_id=? ORDER BY operation_id"),
    ("change", "SELECT jsonb_build_object('type','change','sequence',seq::text,'kind',kind,'sessionId',session_id,'revisionId',revision_id,'resourceRevision',resource_revision::text,'createdAt',to_char(created_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\" AD')) FROM genesis.changes WHERE owner_id=? ORDER BY seq")
  ]
