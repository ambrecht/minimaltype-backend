{-# LANGUAGE OverloadedStrings #-}

-- Disabled isolated capacity primitive. A pool has one trusted connector and
-- one exact database/login identity. Default work admission remains fail-fast;
-- optional bounded FIFO waiting never changes handle capacity or probe scope.
-- No operation replay, role switching or public runtime wiring.
module Infrastructure.DB.RolePool
  ( RolePool,
    PoolCapacity,
    mkPoolCapacity,
    PoolResult (..),
    PoolWaitPolicy,
    mkPoolWaitPolicy,
    PoolWaitStats (..),
    PoolWaitAgeStats (..),
    poolWaitAgeStats,
    poolWaitStats,
    waitingWork,
    ProbeResult (..),
    PoolState (..),
    PoolInvariant (..),
    withRolePool,
    tryPoolUse,
    tryPoolUseWaiting,
    tryPoolProbe,
    poolState,
  )
where

import Control.Concurrent.STM
import Control.Exception (Exception, Handler (..), SomeException, bracket, catches, mask, onException, throwIO, try)
import Control.Monad (unless, void)
import Data.Maybe (isJust)
import qualified Data.Text as T
import qualified Database.PostgreSQL.LibPQ as PQ
import Database.PostgreSQL.Simple
import qualified Database.PostgreSQL.Simple.Internal as Pg
import GHC.Clock (getMonotonicTimeNSec)

newtype PoolCapacity = PoolCapacity Int

-- A bounded local guard, not a production sizing recommendation. Each pool
-- additionally reserves one physical slot for probes. Sum all role pools,
-- management and operational reserve before configuring a runtime budget.
mkPoolCapacity :: Int -> Maybe PoolCapacity
mkPoolCapacity n
  | n >= 1 && n <= 8 = Just (PoolCapacity n)
  | otherwise = Nothing

data PoolResult a = PoolUsed a | PoolBusy | PoolUnavailable | PoolClosed deriving (Eq, Show)

-- One FIFO waiter at most; deadline is queue admission, not a bound on
-- connector, SQL, response, cleanup or network duration. Millisecond input.
newtype PoolWaitPolicy = PoolWaitPolicy Int

mkPoolWaitPolicy :: Int -> Maybe PoolWaitPolicy
mkPoolWaitPolicy milliseconds
  | milliseconds >= 1 && milliseconds <= 5000 = Just (PoolWaitPolicy milliseconds)
  | otherwise = Nothing

data PoolWaitStats = PoolWaitStats
  { waitEnqueued :: !Integer,
    waitGranted :: !Integer,
    waitFull :: !Integer,
    waitExpired :: !Integer,
    waitCancelled :: !Integer,
    waitClosed :: !Integer,
    waitUnavailable :: !Integer
  }
  deriving (Eq, Show)

emptyWaitStats :: PoolWaitStats
emptyWaitStats = PoolWaitStats 0 0 0 0 0 0 0

-- Aggregate, fixed-width monotonic elapsed admission-attempt-to-terminal
-- histogram for enqueued tickets only; not a per-user trace. Buckets are
-- inclusive upper bounds 1/5/10/25/50/100 ms and >100 ms.
data PoolWaitAgeStats = PoolWaitAgeStats
  { waitAgeSamples :: !Integer,
    waitAgeTotalNanos :: !Integer,
    waitAgeUpTo1ms :: !Integer,
    waitAgeUpTo5ms :: !Integer,
    waitAgeUpTo10ms :: !Integer,
    waitAgeUpTo25ms :: !Integer,
    waitAgeUpTo50ms :: !Integer,
    waitAgeUpTo100ms :: !Integer,
    waitAgeOver100ms :: !Integer
  }
  deriving (Eq, Show)

emptyWaitAge :: PoolWaitAgeStats
emptyWaitAge = PoolWaitAgeStats 0 0 0 0 0 0 0 0 0

recordWaitAge :: TVar Lane -> Integer -> IO ()
recordWaitAge lane begun = do
  now <- toInteger <$> getMonotonicTimeNSec
  recordWaitAgeAt lane begun now

recordWaitAgeAt :: TVar Lane -> Integer -> Integer -> IO ()
recordWaitAgeAt lane begun now = do
  let age = max 0 (now - begun)
  atomically $ modifyTVar' lane $ \state ->
    let stats = waitingAge state
        sampled = stats {waitAgeSamples = waitAgeSamples stats + 1, waitAgeTotalNanos = waitAgeTotalNanos stats + age}
        bucketed
          | age <= 1000000 = sampled {waitAgeUpTo1ms = waitAgeUpTo1ms stats + 1}
          | age <= 5000000 = sampled {waitAgeUpTo5ms = waitAgeUpTo5ms stats + 1}
          | age <= 10000000 = sampled {waitAgeUpTo10ms = waitAgeUpTo10ms stats + 1}
          | age <= 25000000 = sampled {waitAgeUpTo25ms = waitAgeUpTo25ms stats + 1}
          | age <= 50000000 = sampled {waitAgeUpTo50ms = waitAgeUpTo50ms stats + 1}
          | age <= 100000000 = sampled {waitAgeUpTo100ms = waitAgeUpTo100ms stats + 1}
          | otherwise = sampled {waitAgeOver100ms = waitAgeOver100ms stats + 1}
     in state {waitingAge = bucketed}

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
    closed :: Bool,
    pendingTicket :: Maybe Integer,
    nextTicket :: !Integer,
    waitingStats :: !PoolWaitStats,
    waitingAge :: !PoolWaitAgeStats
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
    emptyLane n = Lane (replicate n Nothing) 0 0 False Nothing 0 emptyWaitStats emptyWaitAge

    closeAdmission state =
      let stats = waitingStats state
       in state {closed = True, available = [], pendingTicket = Nothing, waitingStats = stats {waitClosed = waitClosed stats + if isJust (pendingTicket state) then 1 else 0}}

    drain (RolePool _ _ _ work probe) = mask $ \restore -> do
      cached <- atomically $ do
        a <- readTVar work
        b <- readTVar probe
        writeTVar work (closeAdmission a)
        writeTVar probe (closeAdmission b)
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
tryPoolUse pool@(RolePool _ _ _ work _) = withLease pool work (atomically (checkout work))

poolWaitStats :: RolePool -> IO PoolWaitStats
poolWaitStats (RolePool _ _ _ work _) = waitingStats <$> readTVarIO work

poolWaitAgeStats :: RolePool -> IO PoolWaitAgeStats
poolWaitAgeStats (RolePool _ _ _ work _) = waitingAge <$> readTVarIO work

waitingWork :: RolePool -> IO Int
waitingWork (RolePool _ _ _ work _) = (\state -> if isJust (pendingTicket state) then 1 else 0) <$> readTVarIO work

tryPoolUseWaiting :: PoolWaitPolicy -> RolePool -> (Connection -> IO a) -> IO (PoolResult a)
tryPoolUseWaiting policy pool@(RolePool _ _ _ work _) = withLease pool work (checkoutWaiting policy work)

-- The independent reservation never borrows business capacity. Busy probe
-- is explicitly in-flight/unknown, not an outage; the future runtime must
-- apply bounded freshness/supervision rather than manufacture readiness PASS.
tryPoolProbe :: RolePool -> (Connection -> IO Bool) -> IO ProbeResult
tryPoolProbe pool@(RolePool _ _ _ _ probe) action =
  ( do
      result <- withLease pool probe (atomically (checkout probe)) action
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
    else
      if isJust (pendingTicket state)
        then pure PoolBusy -- never steal the FIFO head
        else case available state of
          connection : rest -> do
            writeTVar lane state {available = rest, leased = leased state + 1}
            pure (PoolUsed connection)
          [] -> pure (if leased state > 0 then PoolBusy else PoolUnavailable)

-- A single pending ticket is a bounded FIFO: an immediate request may not
-- bypass it even if the existing lease has returned its handle. Only the
-- head takes a slot. No timer is created for immediate/full/unavailable calls.
beginWait :: TVar Lane -> STM (Either Integer (PoolResult (Maybe Connection)))
beginWait lane = do
  state <- readTVar lane
  let stats = waitingStats state
  if closed state
    then pure (Right PoolClosed)
    else case pendingTicket state of
      Just _ -> do
        writeTVar lane state {waitingStats = stats {waitFull = waitFull stats + 1}}
        pure (Right PoolBusy)
      Nothing -> case available state of
        _ : _ -> Right <$> checkout lane
        [] | leased state == 0 -> pure (Right PoolUnavailable)
        [] -> do
          let ticket = nextTicket state
          writeTVar lane state {pendingTicket = Just ticket, nextTicket = ticket + 1, waitingStats = stats {waitEnqueued = waitEnqueued stats + 1}}
          pure (Left ticket)

removePending :: TVar Lane -> Integer -> (PoolWaitStats -> PoolWaitStats) -> STM ()
removePending lane ticket update = do
  state <- readTVar lane
  if pendingTicket state == Just ticket
    then writeTVar lane state {pendingTicket = Nothing, waitingStats = update (waitingStats state)}
    else pure ()

awaitTicket :: TVar Lane -> Integer -> TVar Bool -> STM (PoolResult (Maybe Connection))
awaitTicket lane ticket timer = do
  state <- readTVar lane
  expired <- readTVar timer
  if closed state
    then pure PoolClosed -- closeAdmission already removed/counts the ticket
    else
      if expired
        then removePending lane ticket (\stats -> stats {waitExpired = waitExpired stats + 1}) >> pure PoolBusy
        else do
          check (pendingTicket state == Just ticket)
          case available state of
            connection : rest -> do
              writeTVar lane state {available = rest, leased = leased state + 1, pendingTicket = Nothing}
              pure (PoolUsed connection)
            [] | leased state == 0 -> removePending lane ticket (\stats -> stats {waitUnavailable = waitUnavailable stats + 1}) >> pure PoolUnavailable
            [] -> retry

-- Called with async exceptions masked by withLease. A blocked STM retry is
-- interruptible; a committed dequeue transfers ownership before any unmask.
-- An exception while pending removes only that exact ticket, not a successor.
checkoutWaiting :: PoolWaitPolicy -> TVar Lane -> IO (PoolResult (Maybe Connection))
checkoutWaiting (PoolWaitPolicy milliseconds) lane = do
  begun <- toInteger <$> getMonotonicTimeNSec
  let deadline = begun + toInteger milliseconds * 1000000
  choice <- atomically (beginWait lane)
  case choice of
    Right result -> pure result
    Left ticket -> do
      result <-
        ( do
            now <- toInteger <$> getMonotonicTimeNSec
            timer <- registerDelay (fromInteger (max 0 ((deadline - now + 999) `div` 1000)))
            atomically (awaitTicket lane ticket timer)
          )
          `onException` (atomically (removePending lane ticket (\stats -> stats {waitCancelled = waitCancelled stats + 1})) >> recordWaitAge lane begun)
      -- Exactly one aggregate terminal observation per accepted ticket.
      case result of
        PoolUsed cached -> do
          -- A delayed timer callback must not allow expired work. The slot
          -- is already owned; return it without opening or calling anything.
          now <- toInteger <$> getMonotonicTimeNSec
          recordWaitAgeAt lane begun now
          if now >= deadline
            then do
              atomically $ modifyTVar' lane (\state -> let stats = waitingStats state in state {waitingStats = stats {waitExpired = waitExpired stats + 1}})
              returned <- release lane cached True
              unless returned (throwIO ConnectionCloseUncertain)
              pure PoolBusy
            else do
              atomically $ modifyTVar' lane (\state -> let stats = waitingStats state in state {waitingStats = stats {waitGranted = waitGranted stats + 1}})
              pure result
        _ -> recordWaitAge lane begun >> pure result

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

withLease :: RolePool -> TVar Lane -> IO (PoolResult (Maybe Connection)) -> (Connection -> IO a) -> IO (PoolResult a)
withLease (RolePool database role connector _ _) lane acquire action = mask $ \restore -> do
  choice <- acquire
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
