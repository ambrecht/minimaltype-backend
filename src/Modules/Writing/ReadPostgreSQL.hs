{-# LANGUAGE OverloadedStrings #-}

module Modules.Writing.ReadPostgreSQL (loadArchivedSession) where

import Control.Monad (unless)
import Core.Error
import Core.Types
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Database.PostgreSQL.Simple
import Database.PostgreSQL.Simple.FromRow (FromRow (..), field)
import Database.PostgreSQL.Simple.Types (PGArray (..))
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (ReadOwnArchive))
import Modules.Identity.Context
import Modules.Writing.Domain
import Modules.Writing.ReadModel

-- Explicit persistence projection, not the public response model.
data SessionRow = SessionRow
  { rowSchema :: Int,
    rowBytes :: B.ByteString,
    rowDigest :: T.Text,
    rowCodeUnits :: Int,
    rowStarted :: Maybe UTCTime,
    rowCompleted :: UTCTime,
    rowArchived :: UTCTime,
    rowRevision :: Int64,
    rowTrashed :: Maybe UTCTime,
    rowTitle :: Maybe T.Text,
    rowTags :: PGArray T.Text,
    rowStatus :: T.Text,
    rowMetadataVersion :: Int
  }

instance FromRow SessionRow where
  fromRow =
    SessionRow
      <$> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field
      <*> field

loadArchivedSession ::
  Connection ->
  AccountContext ->
  AccountId ->
  SessionId ->
  IO (Either DomainError (Maybe ArchivedSession))
loadArchivedSession connection context expectedAccount session = asResult $
  withAuthorizedAccount connection context expectedAccount ReadOwnArchive SharedRead $ \transactionConnection owner _ -> do
    let resource = sessionUUID session
    purged <-
      query
        transactionConnection
        "SELECT EXISTS (SELECT 1 FROM genesis.purged_sessions WHERE owner_id = ? AND session_id = ?)"
        (owner, resource) ::
        IO [Only Bool]
    case purged of
      [Only True] -> reject SessionPurged
      [Only False] -> pure ()
      _ -> reject UnexpectedStorage
    rows <-
      query
        transactionConnection
        "SELECT original.schema_version, original.original_utf8, \
        \       encode(original.original_sha256, 'hex'), original.utf16_units, \
        \       original.started_at, original.completed_at, original.archived_at, \
        \       state.revision, state.trashed_at, state.title, state.tags, state.status, state.metadata_version \
        \FROM genesis.originals AS original \
        \JOIN genesis.session_state AS state \
        \  ON state.owner_id = original.owner_id AND state.session_id = original.session_id \
        \WHERE original.owner_id = ? AND original.session_id = ?"
        (owner, resource)
    case rows of
      [] -> do
        -- A missing lifecycle row is a storage error, not a fictional 404.
        originalExists <-
          query
            transactionConnection
            "SELECT EXISTS (SELECT 1 FROM genesis.originals WHERE owner_id = ? AND session_id = ?)"
            (owner, resource) ::
            IO [Only Bool]
        if originalExists == [Only False] then pure Nothing else reject UnexpectedStorage
      [row] -> Just <$> decodeStoredSession expectedAccount session row
      _ -> reject UnexpectedStorage

decodeStoredSession :: AccountId -> SessionId -> SessionRow -> IO ArchivedSession
decodeStoredSession owner session row = do
  unless (rowSchema row == 1 && rowRevision row > 0 && rowMetadataVersion row == 1) (reject UnexpectedStorage)
  unless (maybe True (<= rowCompleted row) (rowStarted row)) (reject UnexpectedStorage)
  originalTextFromDB <- either (const (reject UnexpectedStorage)) pure (TE.decodeUtf8' (rowBytes row))
  original <- either (const (reject UnexpectedStorage)) pure (mkOriginal originalTextFromDB)
  unless
    ( originalBytes original == rowBytes row
        && originalDigest original == rowDigest row
        && utf16Units original == rowCodeUnits row
    )
    (reject UnexpectedStorage)
  metadata <- either reject pure (validatedMetadata (rowTitle row) (fromPGArray (rowTags row)) (rowStatus row))
  pure
    ( ArchivedSession
        owner
        session
        original
        (rowStarted row)
        (rowCompleted row)
        (rowArchived row)
        (rowRevision row)
        (rowTrashed row)
        metadata
    )
