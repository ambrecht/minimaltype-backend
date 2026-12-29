{-# LANGUAGE OverloadedStrings #-}

module Modules.Writing.PostgreSQL
  ( ArchiveResult (..),
    archiveSession,
    loadOriginal,
  )
where

import Control.Monad (unless, when)
import Core.Error
import Core.Types
import Data.Aeson (encode)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Int (Int64)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Data.UUID (UUID)
import Database.PostgreSQL.Simple
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (..))
import Modules.Identity.Context
import Modules.Writing.Contract.V1
import Modules.Writing.Domain

-- All writes beneath archiveSession belong to one PostgreSQL transaction.
-- Named persistence steps do not open their own transactions or connections.
data ArchiveResult = ArchiveResult
  { createdNew :: Bool,
    archiveReceipt :: ArchiveReceipt
  }
  deriving (Eq, Show)

data StoredOriginal = StoredOriginal
  { storedBytes :: B.ByteString,
    storedStartedAt :: Maybe UTCTime,
    storedCompletedAt :: UTCTime,
    storedSchemaVersion :: Int,
    storedArchiveSequence :: Int64
  }

data StoredReceipt = StoredReceipt
  { receiptSessionKey :: UUID,
    receiptFingerprint :: B.ByteString,
    receiptArchiveSequence :: Int64,
    receiptKind :: T.Text
  }

archiveSession ::
  Connection ->
  AccountContext ->
  AccountId ->
  ArchiveRequest ->
  IO (Either DomainError ArchiveResult)
archiveSession connection context expectedAccount request
  | accountId context /= expectedAccount = pure (Left WrongAccount)
  | otherwise = asResult $ do
      validatedRequest <- either reject pure (validateRequest request)
      withAuthorizedAccount connection context expectedAccount ArchiveSession ExclusiveWrite $ \transactionConnection owner previousSequence -> do
        rejectDeletedOrTrashedSession transactionConnection owner validatedRequest
        existingReceipt <- findOperationReceipt transactionConnection owner (arOperation validatedRequest)
        existingOriginal <- findOriginal transactionConnection owner (arSession validatedRequest)
        case (existingReceipt, existingOriginal) of
          (Just receipt, Just original) ->
            replayVerifiedOperation expectedAccount validatedRequest receipt original
          (Just _, Nothing) -> reject OperationConflict
          (Nothing, Just original) ->
            acknowledgeExistingOriginal transactionConnection expectedAccount owner validatedRequest original
          (Nothing, Nothing) ->
            archiveNewOriginal transactionConnection expectedAccount owner validatedRequest previousSequence

rejectDeletedOrTrashedSession :: Connection -> UUID -> ArchiveRequest -> IO ()
rejectDeletedOrTrashedSession connection owner request = do
  let session = sessionUUID (arSession request)
      operation = operationUUID (arOperation request)
  tombstone <-
    query
      connection
      "SELECT EXISTS ( \
      \  SELECT 1 FROM genesis.purged_sessions \
      \  WHERE owner_id = ? AND session_id = ? \
      \) OR EXISTS ( \
      \  SELECT 1 FROM genesis.purged_operations \
      \  WHERE owner_id = ? AND operation_id = ? \
      \)"
      (owner, session, owner, operation) ::
      IO [Only Bool]
  when (tombstone == [Only True]) (reject SessionPurged)
  lifecycle <-
    query
      connection
      "SELECT trashed_at \
      \FROM genesis.session_state \
      \WHERE owner_id = ? AND session_id = ?"
      (owner, session) ::
      IO [Only (Maybe UTCTime)]
  case lifecycle of
    [Only (Just _)] -> reject SessionTrashed
    [Only Nothing] -> pure ()
    [] -> pure ()
    _ -> reject UnexpectedStorage

findOperationReceipt :: Connection -> UUID -> OperationId -> IO (Maybe StoredReceipt)
findOperationReceipt connection owner operation = do
  rows <-
    query
      connection
      "SELECT session_id, request_sha256, change_seq, kind \
      \FROM genesis.operation_receipts \
      \WHERE owner_id = ? AND operation_id = ?"
      (owner, operationUUID operation) ::
      IO [(UUID, Binary B.ByteString, Int64, T.Text)]
  case rows of
    [] -> pure Nothing
    [(session, Binary fingerprint, sequenceNo, kind)] ->
      pure (Just (StoredReceipt session fingerprint sequenceNo kind))
    _ -> reject UnexpectedStorage

findOriginal :: Connection -> UUID -> SessionId -> IO (Maybe StoredOriginal)
findOriginal connection owner session = do
  rows <-
    query
      connection
      "SELECT original_utf8, started_at, completed_at, schema_version, archive_seq \
      \FROM genesis.originals \
      \WHERE owner_id = ? AND session_id = ?"
      (owner, sessionUUID session) ::
      IO [(Binary B.ByteString, Maybe UTCTime, UTCTime, Int, Int64)]
  case rows of
    [] -> pure Nothing
    [(Binary bytes, started, completed, schema, sequenceNo)] ->
      pure (Just (StoredOriginal bytes started completed schema sequenceNo))
    _ -> reject UnexpectedStorage

matchesOriginalExactly :: ArchiveRequest -> StoredOriginal -> Bool
matchesOriginalExactly request original =
  storedSchemaVersion original == 1
    && storedBytes original == originalBytes (arOriginal request)
    && storedStartedAt original == arStarted request
    && storedCompletedAt original == arCompleted request

makeReceipt :: AccountId -> ArchiveRequest -> Int64 -> ArchiveReceipt
makeReceipt owner request sequenceNo =
  ArchiveReceipt
    { receiptAccount = owner,
      receiptSession = arSession request,
      receiptOperation = arOperation request,
      receiptDigest = originalDigest (arOriginal request),
      receiptCompleted = arCompleted request,
      receiptSequence = sequenceNo
    }

replayVerifiedOperation ::
  AccountId -> ArchiveRequest -> StoredReceipt -> StoredOriginal -> IO ArchiveResult
replayVerifiedOperation owner request receipt original = do
  let matchesArchiveOperation =
        receiptSessionKey receipt == sessionUUID (arSession request)
          && receiptKind receipt == "archive"
          && receiptFingerprint receipt == requestFingerprint request
      matchesArchiveReference =
        receiptArchiveSequence receipt == storedArchiveSequence original
  unless matchesArchiveOperation (reject OperationConflict)
  unless matchesArchiveReference (reject OperationConflict)
  unless (matchesOriginalExactly request original) (reject OperationConflict)
  pure (ArchiveResult False (makeReceipt owner request (receiptArchiveSequence receipt)))

acknowledgeExistingOriginal ::
  Connection -> AccountId -> UUID -> ArchiveRequest -> StoredOriginal -> IO ArchiveResult
acknowledgeExistingOriginal connection account owner request original = do
  unless (matchesOriginalExactly request original) (reject OperationConflict)
  let receipt = makeReceipt account request (storedArchiveSequence original)
  persistReceipt connection owner request receipt
  pure (ArchiveResult False receipt)

archiveNewOriginal ::
  Connection -> AccountId -> UUID -> ArchiveRequest -> Int64 -> IO ArchiveResult
archiveNewOriginal connection account owner request previousSequence = do
  when (previousSequence == maxBound) (reject UnexpectedStorage)
  let nextSequence = previousSequence + 1
      session = sessionUUID (arSession request)
      receipt = makeReceipt account request nextSequence
  persistImmutableOriginal connection owner request nextSequence
  initializeSessionLifecycle connection owner session
  enqueueSearchProjection connection owner session
  appendArchiveChange connection owner session nextSequence
  persistReceipt connection owner request receipt
  pure (ArchiveResult True receipt)

persistImmutableOriginal :: Connection -> UUID -> ArchiveRequest -> Int64 -> IO ()
persistImmutableOriginal connection owner request sequenceNo = do
  let original = arOriginal request
  _ <-
    execute
      connection
      "INSERT INTO genesis.originals ( \
      \  owner_id, session_id, schema_version, started_at, completed_at, \
      \  original_utf8, utf16_units, archive_seq \
      \) VALUES (?, ?, 1, ?, ?, ?, ?, ?)"
      ( owner,
        sessionUUID (arSession request),
        arStarted request,
        arCompleted request,
        Binary (originalBytes original),
        utf16Units original,
        sequenceNo
      )
  pure ()

initializeSessionLifecycle :: Connection -> UUID -> UUID -> IO ()
initializeSessionLifecycle connection owner session = do
  _ <-
    execute
      connection
      "INSERT INTO genesis.session_state (owner_id, session_id, revision) \
      \VALUES (?, ?, 1)"
      (owner, session)
  pure ()

enqueueSearchProjection :: Connection -> UUID -> UUID -> IO ()
enqueueSearchProjection connection owner session = do
  _ <-
    execute
      connection
      "INSERT INTO genesis.search_jobs (owner_id, session_id) \
      \VALUES (?, ?)"
      (owner, session)
  pure ()

appendArchiveChange :: Connection -> UUID -> UUID -> Int64 -> IO ()
appendArchiveChange connection owner session sequenceNo = do
  _ <-
    execute
      connection
      "UPDATE genesis.accounts \
      \SET sync_seq = ? \
      \WHERE owner_id = ?"
      (sequenceNo, owner)
  _ <-
    execute
      connection
      "INSERT INTO genesis.changes (owner_id, seq, kind, session_id, resource_revision) \
      \VALUES (?, ?, 'archived', ?, 1)"
      (owner, sequenceNo, session)
  pure ()

persistReceipt :: Connection -> UUID -> ArchiveRequest -> ArchiveReceipt -> IO ()
persistReceipt connection owner request receipt = do
  let serializedReceipt = TE.decodeUtf8 (L.toStrict (encode (receiptValue receipt)))
  _ <-
    execute
      connection
      "INSERT INTO genesis.operation_receipts ( \
      \  owner_id, operation_id, kind, session_id, \
      \  request_sha256, change_seq, receipt \
      \) VALUES (?, ?, 'archive', ?, ?, ?, ?::jsonb)"
      ( owner,
        operationUUID (arOperation request),
        sessionUUID (arSession request),
        Binary (requestFingerprint request),
        receiptSequence receipt,
        serializedReceipt
      )
  pure ()

loadOriginal ::
  Connection ->
  AccountContext ->
  AccountId ->
  SessionId ->
  IO (Either DomainError (Maybe B.ByteString))
loadOriginal connection context expectedAccount session
  | accountId context /= expectedAccount = pure (Left WrongAccount)
  | otherwise = asResult $
      withAuthorizedAccount connection context expectedAccount ReadOwnArchive SharedRead $ \transactionConnection owner _ -> do
        original <- findOriginal transactionConnection owner session
        pure (storedBytes <$> original)
