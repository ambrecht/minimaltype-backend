{-# LANGUAGE OverloadedStrings #-}

-- Disabled production-lane composition and supervised readiness observation.
-- No HTTP, runtime/service configuration, production login or host tuning.
module Infrastructure.DB.RoleComposition
  ( RoleLane (..),
    RolePlan,
    mkRolePlan,
    PoolComposition,
    PoolBudget (..),
    mkPoolComposition,
    compositionBudget,
    RolePools,
    withRoleComposition,
    tryLaneWork,
    tryBearerWorkWaiting,
    bearerWaitStats,
    bearerWaitAgeStats,
    lanePoolState,
    ReadinessPolicy,
    mkReadinessPolicy,
    ReadinessMonitor,
    ReadinessMonitorFailure (..),
    LaneHealth (..),
    LaneReadiness (..),
    ReadinessStatus (..),
    ReadinessSnapshot (..),
    withReadinessMonitor,
    readinessSnapshot,
  )
where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, withAsync)
import Control.Concurrent.STM
import Control.Exception (Exception, bracket_, finally)
import Control.Monad (forM_, forever, guard, when)
import qualified Data.ByteString as B
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Word (Word64)
import Database.PostgreSQL.Simple (Connection)
import GHC.Clock (getMonotonicTimeNSec)
import Infrastructure.DB.RolePool

data RoleLane = ArchiveLane | BearerLane | EntryLane deriving (Eq, Ord, Show, Enum, Bounded)

allLanes :: [RoleLane]
allLanes = [minBound .. maxBound]

-- Both connector and health predicate are trusted internal code. Neither is
-- exposed across a request boundary, and no secret/connection has Show.
data RolePlan = RolePlan T.Text Int PoolCapacity (IO Connection) (Connection -> IO Bool)

mkRolePlan :: T.Text -> Int -> IO Connection -> (Connection -> IO Bool) -> Maybe RolePlan
mkRolePlan role work connector probe = do
  guard (validIdentifier role)
  capacity <- mkPoolCapacity work
  pure (RolePlan role work capacity connector probe)

-- PostgreSQL identifiers are bounded by bytes, not Unicode code points.
validIdentifier :: T.Text -> Bool
validIdentifier name = not (T.null name) && not (T.any (== '\0') name) && B.length (TE.encodeUtf8 name) <= 63

data PoolBudget = PoolBudget
  { configuredConnectionLimit :: Int,
    workHandleSlots :: Int,
    reservedProbeSlots :: Int,
    operationalReserve :: Int
  }
  deriving (Eq, Show)

data PoolComposition = PoolComposition T.Text PoolBudget RolePlan RolePlan RolePlan

-- Exactly archive, bearer and entry lanes, in that order. Distinct expected
-- login names and checked total budget before any connector can run. This
-- bounds local owned handles, not transient remote backends on partitions.
mkPoolComposition :: Int -> Int -> T.Text -> RolePlan -> RolePlan -> RolePlan -> Maybe PoolComposition
mkPoolComposition limit reserve database archive bearer entry = do
  let roles = [archive, bearer, entry]
      login (RolePlan name _ _ _ _) = name
      work (RolePlan _ count _ _ _) = count
      workSlots = sum (map work roles)
      probeSlots = length roles
      total = toInteger workSlots + toInteger probeSlots + toInteger reserve
  guard (validIdentifier database)
  guard (limit > 0 && reserve >= 1 && total <= toInteger limit)
  guard (Set.size (Set.fromList (map login roles)) == length roles)
  pure (PoolComposition database (PoolBudget limit workSlots probeSlots reserve) archive bearer entry)

compositionBudget :: PoolComposition -> PoolBudget
compositionBudget (PoolComposition _ budget _ _ _) = budget

data LaneRuntime = LaneRuntime RolePool (Connection -> IO Bool)

data RolePools = RolePools LaneRuntime LaneRuntime LaneRuntime (TVar Bool)

withRoleComposition :: PoolComposition -> (RolePools -> IO a) -> IO a
withRoleComposition (PoolComposition database _ archive bearer entry) action =
  withPlan archive $ \a -> withPlan bearer $ \b -> withPlan entry $ \e -> do
    supervising <- newTVarIO False
    action (RolePools a b e supervising)
  where
    withPlan (RolePlan login _ capacity connector probe) use =
      withRolePool capacity database login connector (\pool -> use (LaneRuntime pool probe))

laneRuntime :: RolePools -> RoleLane -> LaneRuntime
laneRuntime (RolePools archive bearer entry _) lane = case lane of
  ArchiveLane -> archive
  BearerLane -> bearer
  EntryLane -> entry

-- Deliberately expose work admission only, not the supervisor's probe lane.
tryLaneWork :: RolePools -> RoleLane -> (Connection -> IO a) -> IO (PoolResult a)
tryLaneWork pools lane = case laneRuntime pools lane of
  LaneRuntime pool _ -> tryPoolUse pool

-- Explicit isolated experiment only. Neither Archive nor Entry nor the
-- readiness reservation can acquire the optional bearer FIFO.
tryBearerWorkWaiting :: RolePools -> PoolWaitPolicy -> (Connection -> IO a) -> IO (PoolResult a)
tryBearerWorkWaiting pools policy = case laneRuntime pools BearerLane of
  LaneRuntime pool _ -> tryPoolUseWaiting policy pool

bearerWaitStats :: RolePools -> IO PoolWaitStats
bearerWaitStats pools = case laneRuntime pools BearerLane of
  LaneRuntime pool _ -> poolWaitStats pool

bearerWaitAgeStats :: RolePools -> IO PoolWaitAgeStats
bearerWaitAgeStats pools = case laneRuntime pools BearerLane of
  LaneRuntime pool _ -> poolWaitAgeStats pool

lanePoolState :: RolePools -> RoleLane -> IO PoolState
lanePoolState pools lane = case laneRuntime pools lane of
  LaneRuntime pool _ -> poolState pool

data ReadinessPolicy = ReadinessPolicy Int Word64

-- Milliseconds; a coarse local guard, not a production polling cadence.
-- A sweep completes before sleeping; no catch-up burst, per-role fanout,
-- or unbounded collection of health waiters.
mkReadinessPolicy :: Int -> Int -> Maybe ReadinessPolicy
mkReadinessPolicy intervalMs ttlMs
  | intervalMs >= 100 && intervalMs <= 10000 && ttlMs >= 2 * intervalMs && ttlMs <= 60000 =
      Just (ReadinessPolicy (intervalMs * 1000) (fromIntegral ttlMs * 1000000))
  | otherwise = Nothing

data ReadinessMonitorFailure = ReadinessAlreadyRunning deriving (Eq, Show)

instance Exception ReadinessMonitorFailure

data Observation = Observation Bool Word64

data MonitorState = MonitorState Bool (Map.Map RoleLane Observation)

data ReadinessMonitor = ReadinessMonitor Word64 (TVar MonitorState)

data LaneHealth = FreshHealthy | FreshUnhealthy | UnknownHealth deriving (Eq, Show)

data LaneReadiness = LaneReadiness
  { readinessLane :: RoleLane,
    laneHealth :: LaneHealth,
    observationAgeMillis :: Maybe Word64
  }
  deriving (Eq, Show)

data ReadinessStatus = Ready | NotReadyUnavailable | NotReadyUnknown deriving (Eq, Show)

data ReadinessSnapshot = ReadinessSnapshot
  { readinessStatus :: ReadinessStatus,
    laneReadiness :: [LaneReadiness]
  }
  deriving (Eq, Show)

-- Exactly one supervised worker per scoped composition. Unexpected worker
-- exceptions link to the caller; known probe failure is an observation. On
-- scope exit mark stopped, cancel/join the worker before any pool drains.
-- A blocked network/FFI query can delay the sweep/join; stale snapshots are
-- honestly unknown, not a promise of a hard network shutdown deadline.
withReadinessMonitor :: ReadinessPolicy -> RolePools -> (ReadinessMonitor -> IO a) -> IO a
withReadinessMonitor (ReadinessPolicy interval ttl) pools@(RolePools _ _ _ supervising) action =
  bracket_ claim relinquish $ do
    state <- newTVarIO (MonitorState True Map.empty)
    let monitor = ReadinessMonitor ttl state
        stop = atomically $ modifyTVar' state (\(MonitorState _ observations) -> MonitorState False observations)
    withAsync (supervise interval pools state) $ \worker ->
      (link worker >> action monitor) `finally` stop
  where
    claim = atomically $ do
      active <- readTVar supervising
      when active (throwSTM ReadinessAlreadyRunning)
      writeTVar supervising True
    relinquish = atomically (writeTVar supervising False)

supervise :: Int -> RolePools -> TVar MonitorState -> IO ()
supervise interval pools state = forever $ do
  forM_ allLanes $ \lane -> case laneRuntime pools lane of
    LaneRuntime pool probe -> do
      result <- tryPoolProbe pool probe
      case result of
        ProbeHealthy -> observed lane True
        ProbeUnhealthy -> observed lane False
        ProbeInFlight -> pure ()
        ProbeClosed -> pure ()
  threadDelay interval
  where
    -- Timestamp only after a completed actual probe, never at its start or
    -- on contention. A fresh failure is explicit; stale failure is unknown.
    observed lane healthy = do
      now <- getMonotonicTimeNSec
      atomically $ modifyTVar' state $ \current@(MonitorState running observations) ->
        if running then MonitorState True (Map.insert lane (Observation healthy now) observations) else current

-- Purely read published observations, once atomically, followed by one
-- monotonic clock sample. No DB action, connection acquisition or health
-- job spawned by snapshot reads. Exact TTL boundary is stale.
readinessSnapshot :: ReadinessMonitor -> IO ReadinessSnapshot
readinessSnapshot (ReadinessMonitor ttl state) = do
  MonitorState active observations <- readTVarIO state
  now <- getMonotonicTimeNSec
  let health lane
        | not active = LaneReadiness lane UnknownHealth Nothing
        | otherwise = case Map.lookup lane observations of
            Nothing -> LaneReadiness lane UnknownHealth Nothing
            Just (Observation healthy observed)
              | now < observed -> LaneReadiness lane UnknownHealth Nothing
              | otherwise ->
                  let age = now - observed
                      observedStatus
                        | age >= ttl = UnknownHealth
                        | healthy = FreshHealthy
                        | otherwise = FreshUnhealthy
                   in LaneReadiness lane observedStatus (Just (age `div` 1000000))
      lanes = map health allLanes
      statuses = map laneHealth lanes
      status
        | FreshUnhealthy `elem` statuses = NotReadyUnavailable
        | UnknownHealth `elem` statuses = NotReadyUnknown
        | otherwise = Ready
  pure (ReadinessSnapshot status lanes)
