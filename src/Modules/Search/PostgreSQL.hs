{-# LANGUAGE OverloadedStrings #-}

module Modules.Search.PostgreSQL
  ( ProjectionResult (..),
    projectOne,
    projectionChunks,
    projectNextProduction,
    searchOwnCandidates,
    queueOwnRebuild,
    SearchCandidates (..),
  )
where

import Control.Exception (Exception, throwIO, try)
import Control.Monad (forM_, unless)
import Core.Error (DomainError (..))
import Core.Types (AccountId, SessionId, sessionUUID)
import qualified Data.ByteString as B
import Data.Char (isSpace)
import Data.Int (Int64)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import qualified Database.PostgreSQL.Simple.Transaction as Transaction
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
    projectOwnerJob False transactionConnection owner

-- Separate supervised worker, never authenticates as an author. One global
-- due owner identifier, then owner lock and transaction-local RLS context.
projectNextProduction :: Connection -> IO ProjectionResult
projectNextProduction connection =
  Transaction.withTransactionMode (Transaction.TransactionMode Transaction.ReadCommitted Transaction.ReadWrite) connection $ do
    candidates <- query_ connection "SELECT genesis.prod_next_search_owner()" :: IO [Only (Maybe UUID)]
    case candidates of
      [Only Nothing] -> pure NoPendingJob
      [Only (Just owner)] -> do
        _ <- query connection "SELECT set_config('app.owner_id',?,true)" (Only (UUID.toText owner)) :: IO [Only T.Text]
        locked <- query_ connection "SELECT genesis.prod_lock_search_owner()" :: IO [Only Bool]
        if locked == [Only True] then projectOwnerJob True connection owner else pure NoPendingJob
      _ -> fail "invalid search scheduler selection"

projectOwnerJob :: Bool -> Connection -> UUID -> IO ProjectionResult
projectOwnerJob rebuild connection owner = do
  pending <- claimNextPendingJob connection owner
  case pending of
    Nothing -> pure NoPendingJob
    Just job -> do
      source <- loadProjectionSource connection owner (jobSession job)
      case source of
        Nothing -> markInvalidOriginal connection owner job
        Just original -> indexAndRecordResult rebuild connection owner job original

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
      "SELECT original_utf8, encode(original_sha256,'hex'), utf16_units \
      \FROM genesis.originals \
      \WHERE owner_id = ? AND session_id = ?"
      (owner, session) ::
      IO [(Binary B.ByteString, T.Text, Int)]
  pure $ case rows of
    [(Binary bytes, digest, units)]
      | Right decoded <- TE.decodeUtf8' bytes,
        Right original <- mkOriginal decoded,
        originalDigest original == digest,
        utf16Units original == units ->
          Just original
    _ -> Nothing

indexAndRecordResult :: Bool -> Connection -> UUID -> PendingJob -> Original -> IO ProjectionResult
indexAndRecordResult rebuild connection owner job original = do
  -- Projection and all chunks either succeed together or roll back to the
  -- savepoint. This job transaction can still commit bounded retry metadata.
  result <- try $ try $ withSavepoint connection $ do
    -- Only the dedicated worker may replace reconstructible derived rows.
    -- The savepoint preserves prior derived state on any failed rebuild.
    if rebuild
      then do
        _ <- execute connection "DELETE FROM genesis.search_chunks WHERE owner_id=? AND session_id=?" (owner, jobSession job)
        _ <- execute connection "DELETE FROM genesis.search_projection WHERE owner_id=? AND session_id=?" (owner, jobSession job)
        pure ()
      else pure ()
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

-- Bounded, owner-scoped candidate IDs. The independent original endpoint
-- remains the authoritative source; no snippets/full text in this response.
data SearchCandidates = SearchCandidates [UUID] (Maybe UUID) Bool Bool deriving (Eq, Show)

searchOwnCandidates :: Connection -> AccountContext -> AccountId -> T.Text -> Int -> Maybe SessionId -> IO (Either DomainError SearchCandidates)
searchOwnCandidates connection context expected text limit after
  | T.null (T.strip text) || T.length text > 1000 || B.length (TE.encodeUtf8 text) > 4000 || T.any (== '\0') text || limit < 1 || limit > 100 = pure (Left InvalidJson)
  | otherwise = asResult $
      withAuthorizedAccount connection context expected ReadOwnArchive SharedRead $ \transaction owner _ -> do
        rows <- query transaction "SELECT DISTINCT chunk.session_id FROM genesis.search_chunks chunk JOIN genesis.search_jobs job USING(owner_id,session_id) JOIN genesis.session_state state USING(owner_id,session_id) WHERE chunk.owner_id=? AND job.state='indexed' AND state.trashed_at IS NULL AND (CAST(? AS uuid) IS NULL OR chunk.session_id>?) AND to_tsvector('simple'::regconfig,chunk.text_for_search) @@ plainto_tsquery('simple'::regconfig,?) ORDER BY chunk.session_id LIMIT ?" (owner, sessionUUID <$> after, sessionUUID <$> after, text, limit + 1) :: IO [Only UUID]
        status <- query transaction "SELECT EXISTS(SELECT 1 FROM genesis.search_jobs WHERE owner_id=? AND state='pending'),EXISTS(SELECT 1 FROM genesis.search_jobs WHERE owner_id=? AND state='failed')" (owner, owner) :: IO [(Bool, Bool)]
        let ids = [session | Only session <- take limit rows]
            next = if length rows > limit then case reverse ids of lastId : _ -> Just lastId; _ -> Nothing else Nothing
        case status of
          [(pending, failed)] -> pure (SearchCandidates ids next pending failed)
          _ -> reject UnexpectedStorage

-- Requeue one exact retained session; repeated pending requests coalesce.
-- Never delete or rewrite original, receipt, state or sync sequence.
queueOwnRebuild :: Connection -> AccountContext -> AccountId -> SessionId -> IO (Either DomainError Bool)
queueOwnRebuild connection context expected session = asResult $
  withAuthorizedAccount connection context expected ReadOwnArchive SharedRead $ \transaction owner _ -> do
    let resource = sessionUUID session
    rows <- query transaction "SELECT state,COALESCE(rebuild_requested_at>clock_timestamp()-interval '1 minute',false) FROM genesis.search_jobs WHERE owner_id=? AND session_id=? FOR UPDATE" (owner, resource) :: IO [(T.Text, Bool)]
    case rows of
      [] -> pure False
      [("pending", _)] -> pure True
      [(_, True)] -> pure True
      [(_, False)] -> do
        changed <- execute transaction "UPDATE genesis.search_jobs SET state='pending',attempts=0,next_attempt_at=clock_timestamp(),last_error=NULL,rebuild_requested_at=clock_timestamp() WHERE owner_id=? AND session_id=?" (owner, resource)
        if changed == (1 :: Int64) then pure True else reject UnexpectedStorage
      _ -> reject UnexpectedStorage
