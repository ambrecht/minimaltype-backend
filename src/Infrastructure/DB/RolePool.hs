{-# LANGUAGE OverloadedStrings #-}

-- Disabled isolated capacity primitive. A pool has one trusted connector and
-- one exact database/login identity. No wait queue, operation replay, role
-- switching, public runtime wiring, or cross-role connection sharing.
module Infrastructure.DB.RolePool
  ( RolePool,
    PoolCapacity,
    mkPoolCapacity,
    PoolResult (..),
    ProbeResult (..),
    PoolState (..),
    PoolInvariant (..),
    withRolePool,
    tryPoolUse,
    tryPoolProbe,
    poolState,
  )
where

import Control.Concurrent.STM
import Control.Exception (Exception, Handler (..), SomeException, bracket, catches, mask, throwIO, try)
import Control.Monad (unless, void)
import Data.Maybe (isJust)
import qualified Data.Text as T
import qualified Database.PostgreSQL.LibPQ as PQ
import Database.PostgreSQL.Simple
import qualified Database.PostgreSQL.Simple.Internal as Pg

newtype PoolCapacity = PoolCapacity Int

-- A bounded local guard, not a production sizing recommendation. Each pool
-- additionally reserves one physical slot for probes. Sum all role pools,
-- management and operational reserve before configuring a runtime budget.
mkPoolCapacity :: Int -> Maybe PoolCapacity
mkPoolCapacity n
  | n >= 1 && n <= 8 = Just (PoolCapacity n)
  | otherwise = Nothing

data PoolResult a = PoolUsed a | PoolBusy | PoolUnavailable | PoolClosed deriving (Eq, Show)

data ProbeResult = ProbeHealthy | ProbeUnhealthy | ProbeInFlight | ProbeClosed deriving (Eq, Show)

data PoolState = PoolState
  { availableWork :: Int,
    leasedWork :: Int,
    quarantinedWork :: Int,
    probeLeased :: Bool,
    probeQuarantined :: Bool,
    admissionClosed :: Bool
  }
  deriving (Eq, Show)

-- No SQL or caller-provided data in these diagnostic values.
data PoolInvariant = ConnectionNotIdle | UnexpectedConnectionIdentity | ConnectionPolicyChanged | ConnectionCloseUncertain deriving (Eq, Show)

instance Exception PoolInvariant

data Lane = Lane
  { available :: [Maybe Connection],
    leased :: Int,
    quarantined :: Int,
    closed :: Bool
  }

data RolePool = RolePool T.Text T.Text (IO Connection) (TVar Lane) (TVar Lane)

-- The connector owns cleanup for any failure before it returns a connection.
-- The caller owns structured concurrency: do not escape/fork the raw callback
-- connection, nest checkout, or end the scope from a leased callback. Scope
-- release closes admission first, waits for admitted workers, then drains.
-- This is not a hard network shutdown deadline; the supervisor must join or
-- cancel its workers, and uncancellable network/FFI cleanup can still stall.
withRolePool :: PoolCapacity -> T.Text -> T.Text -> IO Connection -> (RolePool -> IO a) -> IO a
withRolePool (PoolCapacity capacity) database role connector = bracket create drain
  where
    create = atomically $ RolePool database role connector <$> newTVar (emptyLane capacity) <*> newTVar (emptyLane 1)
    emptyLane n = Lane (replicate n Nothing) 0 0 False

    drain (RolePool _ _ _ work probe) = mask $ \restore -> do
      cached <- atomically $ do
        a <- readTVar work
        b <- readTVar probe
        writeTVar work a {closed = True, available = []}
        writeTVar probe b {closed = True, available = []}
        pure [connection | Just connection <- available a <> available b]
      closedAll <- mapM closeSafely cached
      -- Returned leased connections close themselves once admission has
      -- closed. Even if the supervisor's wait is cancelled, no connection
      -- is cached in the closed pool after its worker eventually exits.
      uncertain <- restore $ atomically $ do
        a <- readTVar work
        b <- readTVar probe
        check (leased a == 0 && leased b == 0)
        pure (quarantined a + quarantined b /= 0)
      unless (and closedAll && not uncertain) (throwIO ConnectionCloseUncertain)

poolState :: RolePool -> IO PoolState
poolState (RolePool _ _ _ work probe) = atomically $ do
  a <- readTVar work
  b <- readTVar probe
  pure (PoolState (length (available a)) (leased a) (quarantined a) (leased b /= 0) (quarantined b /= 0) (closed a))

tryPoolUse :: RolePool -> (Connection -> IO a) -> IO (PoolResult a)
tryPoolUse pool@(RolePool _ _ _ work _) = withLease pool work

-- The independent reservation never borrows business capacity. Busy probe
-- is explicitly in-flight/unknown, not an outage; the future runtime must
-- apply bounded freshness/supervision rather than manufacture readiness PASS.
tryPoolProbe :: RolePool -> (Connection -> IO Bool) -> IO ProbeResult
tryPoolProbe pool@(RolePool _ _ _ _ probe) action =
  ( do
      result <- withLease pool probe action
      pure $ case result of
        PoolUsed True -> ProbeHealthy
        PoolUsed False -> ProbeUnhealthy
        PoolBusy -> ProbeInFlight
        PoolUnavailable -> ProbeUnhealthy
        PoolClosed -> ProbeClosed
  )
    `catches` [ Handler (unhealthy :: SqlError -> IO ProbeResult),
                Handler (unhealthy :: IOError -> IO ProbeResult),
                Handler (unhealthy :: QueryError -> IO ProbeResult),
                Handler (unhealthy :: FormatError -> IO ProbeResult),
                Handler (unhealthy :: ResultError -> IO ProbeResult),
                Handler (unhealthy :: PoolInvariant -> IO ProbeResult)
              ]
  where
    unhealthy _ = pure ProbeUnhealthy

checkout :: TVar Lane -> STM (PoolResult (Maybe Connection))
checkout lane = do
  state <- readTVar lane
  if closed state
    then pure PoolClosed
    else case available state of
      connection : rest -> do
        writeTVar lane state {available = rest, leased = leased state + 1}
        pure (PoolUsed connection)
      [] -> pure (if leased state > 0 then PoolBusy else PoolUnavailable)

release :: TVar Lane -> Maybe Connection -> Bool -> IO Bool
release lane cached reusable = do
  closeAfterShutdown <- atomically $ do
    state <- readTVar lane
    if closed state && reusable && isJust cached
      then pure True -- still leased until physical disposal finishes
      else do
        writeTVar lane (finished state cached reusable)
        pure False
  if closeAfterShutdown
    then do
      discarded <- maybe (pure True) closeSafely cached
      atomically $ modifyTVar' lane (\state -> finished state Nothing discarded)
      pure discarded
    else pure reusable
  where
    finished state connection safe =
      state
        { available = if safe && not (closed state) then connection : available state else available state,
          leased = leased state - 1,
          quarantined = quarantined state + if safe then 0 else 1
        }

withLease :: RolePool -> TVar Lane -> (Connection -> IO a) -> IO (PoolResult a)
withLease (RolePool database role connector _ _) lane action = mask $ \restore -> do
  choice <- atomically (checkout lane)
  case choice of
    PoolClosed -> pure PoolClosed
    PoolBusy -> pure PoolBusy
    PoolUnavailable -> pure PoolUnavailable
    PoolUsed cached -> do
      opened <- try (maybe connector pure cached)
      case opened of
        Left failure -> do
          -- Connector contract owns pre-return cleanup, no action ran.
          void (release lane Nothing True)
          throwIO (failure :: SomeException)
        Right connection -> do
          outcome <- try $ restore $ do
            case cached of
              Nothing -> configure database role connection
              Just _ -> validate database role connection
            result <- action connection
            -- A successful return must be idle and clean BEFORE reset; a
            -- leaked transaction, owner, role, or changed deadline is a bug,
            -- never silently rolled back/sanitized into success.
            validate database role connection
            -- Outside any transaction, reset other session-local objects and
            -- settings before reuse, then restore and verify exact policy.
            void (execute_ connection "DISCARD ALL")
            configure database role connection
            pure result
          case outcome of
            Right result -> do
              returned <- release lane (Just connection) True
              unless returned (throwIO ConnectionCloseUncertain)
              pure (PoolUsed result)
            Left failure -> do
              -- Never replay. If physical close cannot be established, the
              -- slot is quarantined rather than opening another connection.
              discarded <- closeSafely connection
              void (release lane Nothing discarded)
              throwIO (failure :: SomeException)

assertIdle :: Connection -> IO ()
assertIdle connection = do
  status <- Pg.withConnection connection PQ.transactionStatus
  unless (status == PQ.TransIdle) (throwIO ConnectionNotIdle)

assertIdentity :: T.Text -> T.Text -> Connection -> IO ()
assertIdentity database role connection = do
  rows <- query_ connection "SELECT current_database(), session_user, current_user, nullif(current_setting('app.owner_id',true),'') IS NULL, rolcanlogin AND NOT (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls) FROM pg_roles WHERE rolname=current_user" :: IO [(T.Text, T.Text, T.Text, Bool, Bool)]
  unless (rows == [(database, role, role, True, True)]) (throwIO UnexpectedConnectionIdentity)

validate :: T.Text -> T.Text -> Connection -> IO ()
validate database role connection = do
  assertIdle connection
  assertIdentity database role connection
  settings <- query_ connection "SELECT current_setting('statement_timeout'),current_setting('lock_timeout'),current_setting('idle_in_transaction_session_timeout')" :: IO [(T.Text, T.Text, T.Text)]
  unless (settings == [("4s", "1s", "5s")]) (throwIO ConnectionPolicyChanged)

configure :: T.Text -> T.Text -> Connection -> IO ()
configure database role connection = do
  assertIdle connection
  assertIdentity database role connection
  void (execute_ connection "SET statement_timeout = '4s'")
  void (execute_ connection "SET lock_timeout = '1s'")
  void (execute_ connection "SET idle_in_transaction_session_timeout = '5s'")
  validate database role connection

closeSafely :: Connection -> IO Bool
closeSafely connection = do
  result <- try (close connection) :: IO (Either SomeException ())
  pure $ case result of
    Left _ -> False
    Right () -> True
