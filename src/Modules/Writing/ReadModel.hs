{-# LANGUAGE OverloadedStrings #-}

module Modules.Writing.ReadModel
  ( SessionStatus (..),
    SessionMetadata,
    metadataTitle,
    metadataTags,
    metadataStatus,
    validatedMetadata,
    ArchivedSession (..),
  )
where

import Core.Error
import Core.Types
import Data.Int (Int64)
import qualified Data.Text as T
import Data.Time (UTCTime)
import Modules.Writing.Domain (Original)

data SessionStatus = Draft | InProgress | Revised | Final deriving (Eq, Show)

-- Only validated metadata is exposed to the transport serializer.
data SessionMetadata = SessionMetadata
  { metadataTitle :: Maybe T.Text,
    metadataTags :: [T.Text],
    metadataStatus :: SessionStatus
  }
  deriving (Eq, Show)

validatedMetadata :: Maybe T.Text -> [T.Text] -> T.Text -> Either DomainError SessionMetadata
validatedMetadata title tags status
  | maybe False ((> 1000) . T.length) title = Left UnexpectedStorage
  | length tags > 100 || any ((> 256) . T.length) tags = Left UnexpectedStorage
  | otherwise = SessionMetadata title tags <$> decodeStatus
  where
    decodeStatus = case status of
      "draft" -> Right Draft
      "in_progress" -> Right InProgress
      "revised" -> Right Revised
      "final" -> Right Final
      _ -> Left UnexpectedStorage

-- Immutable source and mutable organization remain distinct in this read model.
data ArchivedSession = ArchivedSession
  { archivedAccount :: AccountId,
    archivedSession :: SessionId,
    archivedOriginal :: Original,
    archivedStartedAt :: Maybe UTCTime,
    archivedCompletedAt :: UTCTime,
    archivedAt :: UTCTime,
    archivedLifecycleRevision :: Int64,
    archivedTrashedAt :: Maybe UTCTime,
    archivedMetadata :: SessionMetadata
  }
