module Modules.Sync.Snapshot
  ( SnapshotPage (..),
    SnapshotContinuation (..),
    maximumSnapshotSessions,
    maximumPageSessions,
    maximumPageBytes,
    snapshotLifetime,
    manifestByteLimit,
  )
where

import Core.Types
import Data.Int (Int64)
import Data.Text (Text)
import Data.UUID (UUID)
import Modules.Writing.ReadModel (ArchivedSession)

-- Exactly one continuation: a further page or a verified final resume point.
data SnapshotContinuation = MoreSnapshotPages Text | SnapshotComplete Text

data SnapshotPage = SnapshotPage
  { recoveredAccount :: AccountId,
    recoveredEpoch :: UUID,
    recoveredHighWater :: Int64,
    recoveredSnapshot :: UUID,
    recoveredSessions :: [ArchivedSession],
    recoveredContinuation :: SnapshotContinuation
  }

maximumSnapshotSessions, maximumPageSessions, maximumPageBytes, snapshotLifetime, manifestByteLimit :: Int64
maximumSnapshotSessions = 50000
maximumPageSessions = 100
maximumPageBytes = 16 * 1024 * 1024
snapshotLifetime = 60 * 60
manifestByteLimit = 64 * 1024 * 1024
