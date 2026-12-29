{-# LANGUAGE OverloadedStrings #-}

-- Shared persistence decoder: live lifecycle versus a frozen snapshot supplies
-- the same validated projection. It performs no database lookup or privilege.
module Modules.Writing.StoredSession (SessionRow, decodeStoredSession) where

import Control.Monad (unless)
import Core.Error
import Core.Types
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Database.PostgreSQL.Simple.FromRow (FromRow (..), field)
import Database.PostgreSQL.Simple.Types (PGArray (..))
import Infrastructure.DB.Transaction (reject)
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
