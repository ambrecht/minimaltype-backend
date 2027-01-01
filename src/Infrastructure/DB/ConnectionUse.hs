{-# LANGUAGE RankNTypes #-}

-- Internal rank-n lease adapter. A handler can borrow a role-scoped
-- connection for one operation, not own/fork/cache it across the callback.
-- Historical single-slot callers retain their exact admission semantics.
module Infrastructure.DB.ConnectionUse
  ( ConnectionUse,
    slotConnectionUse,
    laneConnectionUse,
    waitingBearerConnectionUse,
    LeaseStats (..),
    observeConnectionUse,
    tryConnectionUse,
  )
where

import Control.Exception (SomeException, catch, mask, throwIO, try)
import Data.IORef
import Database.PostgreSQL.Simple (Connection)
import Infrastructure.DB.ConnectionSlot (DatabaseSlot, tryUseConnection)
import Infrastructure.DB.RoleComposition (RoleLane, RolePools, tryBearerWorkWaiting, tryLaneWork)
import Infrastructure.DB.RolePool (PoolInvariant, PoolResult (..), PoolWaitPolicy)

newtype ConnectionUse = ConnectionUse (forall a. (Connection -> IO a) -> IO (PoolResult a))

slotConnectionUse :: DatabaseSlot -> ConnectionUse
slotConnectionUse slot = ConnectionUse (\action -> maybe PoolBusy PoolUsed <$> tryUseConnection slot action)

laneConnectionUse :: RolePools -> RoleLane -> ConnectionUse
laneConnectionUse pools lane = ConnectionUse (\action -> tryLaneWork pools lane action `catch` unusable)

waitingBearerConnectionUse :: RolePools -> PoolWaitPolicy -> ConnectionUse
waitingBearerConnectionUse pools policy = ConnectionUse (\action -> tryBearerWorkWaiting pools policy action `catch` unusable)

-- Dirty state already rejected/discarded by RolePool; no fallback or retry.
unusable :: PoolInvariant -> IO (PoolResult a)
unusable _ = pure PoolUnavailable

-- Aggregate-only measurements at exact lease adapter boundary. An exception
-- is counted and rethrown, not converted to a new result or retried. Pool
-- invariants already map to unavailable through the historical adapter.
data LeaseStats = LeaseStats
  { leaseUsed :: !Integer,
    leaseBusy :: !Integer,
    leaseUnavailable :: !Integer,
    leaseClosed :: !Integer,
    leaseExceptions :: !Integer
  }
  deriving (Eq, Show)

observeConnectionUse :: ConnectionUse -> IO (ConnectionUse, IO LeaseStats)
observeConnectionUse access = do
  meter <- newIORef (LeaseStats 0 0 0 0 0)
  let record update = atomicModifyIORef' meter (\value -> (update value, ()))
      observed :: (Connection -> IO a) -> IO (PoolResult a)
      observed action = mask $ \restore -> do
        result <- try (restore (tryConnectionUse access action))
        case result of
          Left failure -> do
            record (\value -> value {leaseExceptions = leaseExceptions value + 1})
            throwIO (failure :: SomeException)
          Right outcome -> do
            record $ \value -> case outcome of
              PoolUsed _ -> value {leaseUsed = leaseUsed value + 1}
              PoolBusy -> value {leaseBusy = leaseBusy value + 1}
              PoolUnavailable -> value {leaseUnavailable = leaseUnavailable value + 1}
              PoolClosed -> value {leaseClosed = leaseClosed value + 1}
            pure outcome
  pure (ConnectionUse observed, readIORef meter)

tryConnectionUse :: ConnectionUse -> (Connection -> IO a) -> IO (PoolResult a)
tryConnectionUse (ConnectionUse borrow) = borrow
