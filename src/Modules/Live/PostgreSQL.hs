{-# LANGUAGE OverloadedStrings #-}

-- Explicit nonpublic test-only publication lifecycle. No archive reads,
-- offline replay, reader, SSE or public authorization.
module Modules.Live.PostgreSQL
  ( LiveCommand (..),
    LiveReceipt (..),
    LiveResult (..),
    runPrivateLive,
  )
where

import Control.Monad (unless, when)
import Core.Error
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy
import Modules.Identity.Context
import Modules.Writing.Domain (Original, originalBytes, originalDigest, originalText)

data LiveCommand = StartPrivate UUID | AppendPrivate UUID UUID Original | StopPrivate UUID

data LiveReceipt = LiveReceipt UUID (Maybe UUID) Int T.Text (Maybe T.Text) deriving (Eq, Show)

data LiveResult = LiveResult Bool LiveReceipt deriving (Eq, Show)

commandFields :: LiveCommand -> (T.Text, UUID, Maybe UUID, B.ByteString)
commandFields command = case command of
  StartPrivate broadcast -> ("start", broadcast, Nothing, B.empty)
  AppendPrivate broadcast event segment -> ("append", broadcast, Just event, originalBytes segment)
  StopPrivate broadcast -> ("stop", broadcast, Nothing, B.empty)

commandDigest :: OperationId -> LiveCommand -> B.ByteString
commandDigest operation command =
  let (kind, broadcast, event, bytes) = commandFields command
      ident = TE.encodeUtf8 . UUID.toText
   in BA.convert (hash ("minimaltype.live.private-test.v1\0" <> TE.encodeUtf8 kind <> "\0" <> ident (operationUUID operation) <> "\0" <> ident broadcast <> "\0" <> maybe B.empty ident event <> "\0" <> bytes) :: Digest SHA256)

commandCapability :: LiveCommand -> Capability
commandCapability (StopPrivate _) = ReadOwnArchive
commandCapability _ = PublishLive

validCommand :: LiveCommand -> Bool
validCommand (AppendPrivate _ _ segment) = T.length (originalText segment) <= 5000 && B.length (originalBytes segment) <= 20000
validCommand _ = True

type StoredReceipt = (T.Text, UUID, Maybe UUID, Binary B.ByteString, Int, T.Text, Maybe T.Text)

-- All state transitions and receipts share the exact owner lock and current
-- production bearer authority. No old credentials or entitlement bypass.
runPrivateLive :: Connection -> AccountContext -> AccountId -> OperationId -> LiveCommand -> IO (Either DomainError LiveResult)
runPrivateLive connection context expected operation command
  | not (isProductionContext context) = pure (Left InvalidCredential)
  | not (validCommand command) = pure (Left InvalidJson)
  | otherwise = asResult $
      withAuthorizedAccount connection context expected capability ExclusiveWrite $ \transaction owner _ -> do
        let (kind, broadcast, event, _) = commandFields command
            fingerprint = commandDigest operation command
        existing <- query transaction "SELECT kind,broadcast_id,event_id,request_sha256,sequence,state,encode(segment_sha256,'hex') FROM genesis.prod_live_receipts WHERE owner_id=? AND operation_id=?" (owner, operationUUID operation) :: IO [StoredReceipt]
        result <- case existing of
          [] -> do
            receipt <- applyCommand transaction owner command
            persistReceipt transaction owner operation kind fingerprint receipt
            pure (LiveResult True receipt)
          [(storedKind, storedBroadcast, storedEvent, Binary storedHash, sequenceNo, state, segmentHash)] -> do
            unless ((storedKind, storedBroadcast, storedEvent, storedHash) == (kind, broadcast, event, fingerprint)) (reject OperationConflict)
            verifyReplay transaction owner command sequenceNo state segmentHash
            pure (LiveResult False (LiveReceipt broadcast event sequenceNo state segmentHash))
          _ -> reject UnexpectedStorage
        -- Recheck exact current authority and time after potentially blocking
        -- SQL writes. A revoked/expired caller never receives a new receipt.
        valid <- revalidateContext transaction context
        unless valid (reject InvalidCredential)
        requireCapability transaction owner capability >>= either reject pure
        case command of
          StopPrivate _ -> pure ()
          _ -> ensureActive transaction owner broadcast
        pure result
  where
    capability = commandCapability command

ensureActive :: Connection -> UUID -> UUID -> IO ()
ensureActive connection owner broadcast = do
  active <- query connection "SELECT stopped_at IS NULL AND expires_at>clock_timestamp() FROM genesis.prod_live_broadcasts WHERE owner_id=? AND broadcast_id=?" (owner, broadcast) :: IO [Only Bool]
  unless (active == [Only True]) (reject OperationConflict)

applyCommand :: Connection -> UUID -> LiveCommand -> IO LiveReceipt
applyCommand connection owner command = case command of
  StartPrivate broadcast -> do
    -- Explicit new consent may close an already expired prior test stream;
    -- its segments/receipts are preserved, never automatically published.
    _ <- execute connection "UPDATE genesis.prod_live_broadcasts SET stopped_at=clock_timestamp() WHERE owner_id=? AND stopped_at IS NULL AND expires_at<=clock_timestamp()" (Only owner)
    existing <- query connection "SELECT count(*) FROM (SELECT 1 FROM genesis.prod_live_broadcasts WHERE owner_id=? LIMIT 10) retained" (Only owner) :: IO [Only Int]
    unless (case existing of [Only n] -> n < 10; _ -> False) (reject OperationConflict)
    active <- query connection "SELECT EXISTS(SELECT 1 FROM genesis.prod_live_broadcasts WHERE owner_id=? AND stopped_at IS NULL)" (Only owner) :: IO [Only Bool]
    unless (active == [Only False]) (reject OperationConflict)
    inserted <- execute connection "INSERT INTO genesis.prod_live_broadcasts(owner_id,broadcast_id,created_at,expires_at) SELECT ?,?,observed,observed+interval '15 minutes' FROM (SELECT statement_timestamp() observed) x ON CONFLICT DO NOTHING" (owner, broadcast)
    unless (inserted == 1) (reject OperationConflict)
    pure (LiveReceipt broadcast Nothing 0 "active" Nothing)
  AppendPrivate broadcast event segment -> do
    let bytes = originalBytes segment
    rows <- query connection "UPDATE genesis.prod_live_broadcasts SET last_sequence=last_sequence+1,total_bytes=total_bytes+? WHERE owner_id=? AND broadcast_id=? AND stopped_at IS NULL AND expires_at>clock_timestamp() AND last_sequence<1000 AND total_bytes+?<=2097152 RETURNING last_sequence" (B.length bytes, owner, broadcast, B.length bytes) :: IO [Only Int]
    sequenceNo <- case rows of [Only value] -> pure value; _ -> reject OperationConflict
    inserted <- execute connection "INSERT INTO genesis.prod_live_segments(owner_id,broadcast_id,event_id,sequence,segment_utf8,created_at) VALUES(?,?,?,?,?,clock_timestamp()) ON CONFLICT DO NOTHING" (owner, broadcast, event, sequenceNo, Binary bytes)
    unless (inserted == 1) (reject OperationConflict)
    pure (LiveReceipt broadcast (Just event) sequenceNo "active" (Just (originalDigest segment)))
  StopPrivate broadcast -> do
    rows <- query connection "UPDATE genesis.prod_live_broadcasts SET stopped_at=clock_timestamp() WHERE owner_id=? AND broadcast_id=? AND stopped_at IS NULL RETURNING last_sequence" (owner, broadcast) :: IO [Only Int]
    sequenceNo <- case rows of [Only value] -> pure value; _ -> reject OperationConflict
    pure (LiveReceipt broadcast Nothing sequenceNo "ended" Nothing)

verifyReplay :: Connection -> UUID -> LiveCommand -> Int -> T.Text -> Maybe T.Text -> IO ()
verifyReplay connection owner command sequenceNo state segmentHash = case command of
  StartPrivate broadcast -> do
    ensureActive connection owner broadcast
    unless (sequenceNo == 0 && state == "active" && segmentHash == Nothing) (reject UnexpectedStorage)
  AppendPrivate broadcast event segment -> do
    ensureActive connection owner broadcast
    rows <- query connection "SELECT segment_utf8,sequence,encode(segment_sha256,'hex') FROM genesis.prod_live_segments WHERE owner_id=? AND broadcast_id=? AND event_id=?" (owner, broadcast, event) :: IO [(Binary B.ByteString, Int, T.Text)]
    unless (rows == [(Binary (originalBytes segment), sequenceNo, originalDigest segment)] && state == "active" && segmentHash == Just (originalDigest segment)) (reject UnexpectedStorage)
  StopPrivate broadcast -> do
    rows <- query connection "SELECT last_sequence,stopped_at IS NOT NULL FROM genesis.prod_live_broadcasts WHERE owner_id=? AND broadcast_id=?" (owner, broadcast) :: IO [(Int, Bool)]
    unless (rows == [(sequenceNo, True)] && state == "ended" && segmentHash == Nothing) (reject UnexpectedStorage)

persistReceipt :: Connection -> UUID -> OperationId -> T.Text -> B.ByteString -> LiveReceipt -> IO ()
persistReceipt connection owner operation kind fingerprint (LiveReceipt broadcast event sequenceNo state segmentHash) = do
  inserted <- execute connection "INSERT INTO genesis.prod_live_receipts(owner_id,operation_id,broadcast_id,event_id,kind,request_sha256,sequence,state,segment_sha256,committed_at) VALUES(?,?,?,?,?,?,?,?,decode(?,'hex'),clock_timestamp())" (owner, operationUUID operation, broadcast, event, kind, Binary fingerprint, sequenceNo, state, segmentHash)
  when (inserted /= 1) (reject UnexpectedStorage)
