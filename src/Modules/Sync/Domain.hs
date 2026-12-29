{-# LANGUAGE OverloadedStrings #-}

module Modules.Sync.Domain
  ( Change (..),
    ChangeEvent (..),
    ResourceRevision,
    resourceRevision,
    decodeStoredChange,
    Window (..),
    SyncPage (..),
    validateWindow,
    nextPosition,
  )
where

import Core.Error
import Core.Types (AccountId, SessionId, mkSessionId)
import Data.Int (Int64)
import qualified Data.List as List
import Data.Text (Text)
import Data.UUID (UUID)
import qualified Data.UUID as UUID

newtype ResourceRevision = ResourceRevision Int64 deriving (Eq, Show)

resourceRevision :: ResourceRevision -> Int64
resourceRevision (ResourceRevision revision) = revision

data ChangeEvent
  = Archived
  | MetadataChanged ResourceRevision
  | Trashed ResourceRevision
  | Restored ResourceRevision
  | Refined UUID ResourceRevision
  | Linked ResourceRevision
  | Purged ResourceRevision
  deriving (Eq, Show)

data Change = Change
  { sequenceNumber :: Int64,
    changeSession :: SessionId,
    changeEvent :: ChangeEvent
  }
  deriving (Eq, Show)

-- Fail closed on inconsistent stored events. Only the archive writer currently
-- emits changes; the other constructors describe the approved wire vocabulary.
decodeStoredChange :: Int64 -> UUID -> Text -> Maybe UUID -> Int64 -> Either DomainError Change
decodeStoredChange sequenceId sessionUuid kind revisionId revision
  | sequenceId <= 0 || revision <= 0 = Left UnexpectedStorage
  | otherwise = do
      session <- maybe (Left UnexpectedStorage) Right (mkSessionId (UUID.toText sessionUuid))
      event <- case (kind, revisionId) of
        ("archived", Nothing) | revision == 1 -> Right Archived
        ("metadata", Nothing) -> Right (MetadataChanged version)
        ("trashed", Nothing) -> Right (Trashed version)
        ("restored", Nothing) -> Right (Restored version)
        ("refined", Just identifier) -> Right (Refined identifier version)
        ("linked", Nothing) -> Right (Linked version)
        ("purged", Nothing) -> Right (Purged version)
        _ -> Left UnexpectedStorage
      pure (Change sequenceId session event)
  where
    version = ResourceRevision revision

data Window = Window
  { afterSequence :: Int64,
    highWater :: Int64,
    changes :: [Change],
    hasMore :: Bool
  }
  deriving (Eq, Show)

validateWindow :: Window -> Bool
validateWindow window
  | afterSequence window < 0 = False
  | highWater window < afterSequence window = False
  | length (changes window) > 500 = False
  | not (isContiguous (afterSequence window) (changes window)) = False
  | finalSequence > highWater window = False
  | hasMore window /= (finalSequence < highWater window) = False
  | hasMore window && null (changes window) = False
  | otherwise = True
  where
    finalSequence = lastSequenceInWindow window

isContiguous :: Int64 -> [Change] -> Bool
isContiguous _ [] = True
isContiguous previousSequence (change : remaining) =
  previousSequence < maxBound
    && sequenceNumber change == previousSequence + 1
    && isContiguous (sequenceNumber change) remaining

lastSequenceInWindow :: Window -> Int64
lastSequenceInWindow window =
  List.foldl' (\_ change -> sequenceNumber change) (afterSequence window) (changes window)

nextPosition :: Window -> Maybe Int64
nextPosition window
  | validateWindow window = Just (lastSequenceInWindow window)
  | otherwise = Nothing

-- Wire-independent page assembled from a single authorized account window.
data SyncPage = SyncPage
  { pageAccount :: AccountId,
    pageEpoch :: UUID,
    pageWindow :: Window,
    pageNextCursor :: Text
  }
  deriving (Eq, Show)
