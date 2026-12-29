{-# LANGUAGE OverloadedStrings #-}

module Modules.Search.PostgreSQL
  ( ProjectionResult (..),
    projectOne,
    projectionChunks,
  )
where

import Control.Exception (Exception, throwIO, try)
import Control.Monad (forM_, unless)
import qualified Data.ByteString as B
import Data.Char (isSpace)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.UUID (UUID)
import Database.PostgreSQL.Simple
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (..))
import Modules.Identity.Context
import Modules.Writing.Domain

data ProjectionMismatch = ProjectionMismatch deriving (Show)

instance Exception ProjectionMismatch

data ProjectionResult
  = NoPendingJob
  | Indexed
  | RetryScheduled
  | PermanentFailure
  deriving (Eq, Show)

data PendingJob = PendingJob
  { jobSession :: UUID,
    jobAttempts :: Int
  }

-- PostgreSQL limits each tsvector to less than 1 MB. Keep an individual
-- chunk within 16 KiB UTF-8 by conservatively bounding its scalar count.
-- Prefer ending at whitespace; very long uninterrupted words may split.
-- Search remains candidate retrieval, not exact original substring matching.
projectionChunks :: T.Text -> [T.Text]
projectionChunks text
  | T.null text = []
  | otherwise = firstChunk : projectionChunks remaining
  where
    (bounded, overflow) = T.splitAt 4096 text
    whitespaceFromEnd = T.findIndex isSpace (T.reverse bounded)
    boundary = fmap (T.length bounded -) whitespaceFromEnd
    (firstChunk, remaining) = case boundary of
      Just n
        | not (T.null overflow) && n >= 2048 ->
            let (prefix, suffix) = T.splitAt n bounded in (prefix, suffix <> overflow)
      _ -> (bounded, overflow)

-- One separately committed projection job. Never called by ArchiveSession.
-- Shared account lock and exclusive job lock coordinate revoke/delete and
-- prevent two workers from indexing the same original simultaneously.
projectOne :: Connection -> AccountContext -> IO ProjectionResult
projectOne connection context =
  withAuthorizedAccount connection context (accountId context) ReadOwnArchive SharedRead $ \transactionConnection owner _ -> do
    pending <- claimNextPendingJob transactionConnection owner
    case pending of
      Nothing -> pure NoPendingJob
      Just job -> do
        source <- loadProjectionSource transactionConnection owner (jobSession job)
        case source of
          Nothing -> markInvalidOriginal transactionConnection owner job
          Just original -> indexAndRecordResult transactionConnection owner job original

claimNextPendingJob :: Connection -> UUID -> IO (Maybe PendingJob)
claimNextPendingJob connection owner = do
  rows <-
    query
      connection
      "SELECT session_id, attempts \
      \FROM genesis.search_jobs \
      \WHERE owner_id = ? \
      \  AND state = 'pending' \
      \  AND next_attempt_at <= clock_timestamp() \
      \ORDER BY next_attempt_at, session_id \
      \FOR UPDATE SKIP LOCKED \
      \LIMIT 1"
      (Only owner) ::
      IO [(UUID, Int)]
  case rows of
    [] -> pure Nothing
    [(session, attempts)] -> pure (Just (PendingJob session attempts))
    _ -> fail "invalid job selection"

loadProjectionSource :: Connection -> UUID -> UUID -> IO (Maybe Original)
loadProjectionSource connection owner session = do
  rows <-
    query
      connection
      "SELECT original_utf8 \
      \FROM genesis.originals \
      \WHERE owner_id = ? AND session_id = ?"
      (owner, session) ::
      IO [Only (Binary B.ByteString)]
  pure $ case rows of
    [Only (Binary bytes)]
      | Right decoded <- TE.decodeUtf8' bytes,
        Right original <- mkOriginal decoded ->
          Just original
    _ -> Nothing

indexAndRecordResult :: Connection -> UUID -> PendingJob -> Original -> IO ProjectionResult
indexAndRecordResult connection owner job original = do
  -- Projection and all chunks either succeed together or roll back to the
  -- savepoint. This job transaction can still commit bounded retry metadata.
  result <- try $ try $ withSavepoint connection $ do
    let projection = searchProjection original
    persistSearchProjection connection owner (jobSession job) projection
    indexProjectionChunks connection owner (jobSession job) projection
  case (result :: Either ProjectionMismatch (Either SqlError ())) of
    Right (Right ()) -> markProjectionIndexed connection owner job
    _ -> recordProjectionFailure connection owner job

persistSearchProjection :: Connection -> UUID -> UUID -> T.Text -> IO ()
persistSearchProjection connection owner session text = do
  _ <-
    execute
      connection
      "INSERT INTO genesis.search_projection ( \
      \  owner_id, session_id, projection_version, text_for_search \
      \) VALUES (?, ?, 1, ?) \
      \ON CONFLICT (owner_id, session_id) DO NOTHING"
      (owner, session, text)
  existing <-
    query
      connection
      "SELECT text_for_search \
      \FROM genesis.search_projection \
      \WHERE owner_id = ? AND session_id = ?"
      (owner, session) ::
      IO [Only T.Text]
  unless (existing == [Only text]) (throwIO ProjectionMismatch)

indexProjectionChunks :: Connection -> UUID -> UUID -> T.Text -> IO ()
indexProjectionChunks connection owner session text =
  forM_ (zip [0 :: Int ..] (projectionChunks text)) $ \(chunkNo, chunk) -> do
    _ <-
      execute
        connection
        "INSERT INTO genesis.search_chunks (owner_id, session_id, chunk_no, text_for_search) \
        \VALUES (?, ?, ?, ?)"
        (owner, session, chunkNo, chunk)
    pure ()

markProjectionIndexed :: Connection -> UUID -> PendingJob -> IO ProjectionResult
markProjectionIndexed connection owner job = do
  _ <-
    execute
      connection
      "UPDATE genesis.search_jobs \
      \SET state = 'indexed', last_error = NULL \
      \WHERE owner_id = ? AND session_id = ?"
      (owner, jobSession job)
  pure Indexed

recordProjectionFailure :: Connection -> UUID -> PendingJob -> IO ProjectionResult
recordProjectionFailure connection owner job = do
  let attempt = jobAttempts job + 1
      exhausted = attempt >= 5
      state = if exhausted then ("failed" :: T.Text) else "pending"
      retrySeconds = fromIntegral (2 ^ attempt :: Int) :: Double
  -- Store only a fixed classification, never PostgreSQL error text or input.
  _ <-
    execute
      connection
      "UPDATE genesis.search_jobs \
      \SET state = ?, attempts = ?, last_error = 'projection_failed', \
      \    next_attempt_at = clock_timestamp() + make_interval(secs => ?) \
      \WHERE owner_id = ? AND session_id = ?"
      (state, attempt, retrySeconds, owner, jobSession job)
  pure (if exhausted then PermanentFailure else RetryScheduled)

markInvalidOriginal :: Connection -> UUID -> PendingJob -> IO ProjectionResult
markInvalidOriginal connection owner job = do
  _ <-
    execute
      connection
      "UPDATE genesis.search_jobs \
      \SET state = 'failed', last_error = 'invalid_original' \
      \WHERE owner_id = ? AND session_id = ?"
      (owner, jobSession job)
  pure PermanentFailure
