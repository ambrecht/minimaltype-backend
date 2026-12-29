{-# LANGUAGE OverloadedStrings #-}

module Modules.Sync.Contract.V1 (syncPageValue, snapshotPageValue) where

import Core.Types
import qualified Data.Aeson as JSON
import Data.Int (Int64)
import qualified Data.Text as T
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Modules.Sync.Domain
import Modules.Sync.Snapshot
import Modules.Writing.Contract.V1 (sessionValue)

syncPageValue :: SyncPage -> JSON.Value
syncPageValue page =
  JSON.object
    [ "accountId" JSON..= UUID.toText (accountUUID (pageAccount page)),
      "epoch" JSON..= UUID.toText (pageEpoch page),
      "highWater" JSON..= decimal (highWater window),
      "afterSequence" JSON..= decimal (afterSequence window),
      "nextCursor" JSON..= pageNextCursor page,
      "hasMore" JSON..= hasMore window,
      "changes" JSON..= map changeValue (changes window)
    ]
  where
    window = pageWindow page

changeValue :: Change -> JSON.Value
changeValue change =
  JSON.object
    [ "sequence" JSON..= decimal (sequenceNumber change),
      "sessionId" JSON..= UUID.toText (sessionUUID (changeSession change)),
      "kind" JSON..= kind,
      "revisionId" JSON..= fmap UUID.toText revisionId,
      "resourceRevision" JSON..= decimal revision
    ]
  where
    (kind, revisionId, revision) = eventFields (changeEvent change)

eventFields :: ChangeEvent -> (T.Text, Maybe UUID, Int64)
eventFields Archived = ("archived", Nothing, 1)
eventFields (MetadataChanged revision) = ("metadata", Nothing, resourceRevision revision)
eventFields (Trashed revision) = ("trashed", Nothing, resourceRevision revision)
eventFields (Restored revision) = ("restored", Nothing, resourceRevision revision)
eventFields (Refined identifier revision) = ("refined", Just identifier, resourceRevision revision)
eventFields (Linked revision) = ("linked", Nothing, resourceRevision revision)
eventFields (Purged revision) = ("purged", Nothing, resourceRevision revision)

decimal :: Int64 -> T.Text
decimal = T.pack . show

snapshotPageValue :: SnapshotPage -> JSON.Value
snapshotPageValue page =
  JSON.object
    [ "accountId" JSON..= UUID.toText (accountUUID (recoveredAccount page)),
      "epoch" JSON..= UUID.toText (recoveredEpoch page),
      "highWater" JSON..= decimal (recoveredHighWater page),
      "snapshotId" JSON..= UUID.toText (recoveredSnapshot page),
      "nextPage" JSON..= nextPage,
      "resumeCursor" JSON..= resumeCursor,
      "sessions" JSON..= map sessionValue (recoveredSessions page)
    ]
  where
    (nextPage, resumeCursor) = case recoveredContinuation page of
      MoreSnapshotPages token -> (Just token, Nothing)
      SnapshotComplete cursor -> (Nothing, Just cursor)
