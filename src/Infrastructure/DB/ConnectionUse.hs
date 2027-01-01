{-# LANGUAGE RankNTypes #-}

-- Internal rank-n lease adapter. A handler can borrow a role-scoped
-- connection for one operation, not own/fork/cache it across the callback.
-- Historical single-slot callers retain their exact admission semantics.
module Infrastructure.DB.ConnectionUse
  ( ConnectionUse,
    slotConnectionUse,
    laneConnectionUse,
    tryConnectionUse,
  )
where

import Control.Exception (catch)
import Database.PostgreSQL.Simple (Connection)
import Infrastructure.DB.ConnectionSlot (DatabaseSlot, tryUseConnection)
import Infrastructure.DB.RoleComposition (RoleLane, RolePools, tryLaneWork)
import Infrastructure.DB.RolePool (PoolInvariant, PoolResult (..))

newtype ConnectionUse = ConnectionUse (forall a. (Connection -> IO a) -> IO (PoolResult a))

slotConnectionUse :: DatabaseSlot -> ConnectionUse
slotConnectionUse slot = ConnectionUse (\action -> maybe PoolBusy PoolUsed <$> tryUseConnection slot action)

laneConnectionUse :: RolePools -> RoleLane -> ConnectionUse
laneConnectionUse pools lane = ConnectionUse (\action -> tryLaneWork pools lane action `catch` unusable)
  where
    -- Dirty state was rejected and discarded/quarantined by RolePool. Do
    -- not retry or fall back to another namespace/connection after failure.
    unusable :: PoolInvariant -> IO (PoolResult a)
    unusable _ = pure PoolUnavailable

tryConnectionUse :: ConnectionUse -> (Connection -> IO a) -> IO (PoolResult a)
tryConnectionUse (ConnectionUse borrow) = borrow
