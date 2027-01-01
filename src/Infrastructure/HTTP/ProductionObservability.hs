{-# LANGUAGE OverloadedStrings #-}

-- Bounded, aggregate-only stage operations telemetry. No request path, ID,
-- header, body, bearer, key, SQL diagnostic or manuscript is retained.
module Infrastructure.HTTP.ProductionObservability
  ( RequestMetrics,
    newRequestMetrics,
    observeApplication,
    withProductionObservability,
  )
where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, withAsync)
import Control.Exception (SomeException, mask, throwIO, try)
import Control.Monad (forever)
import qualified Data.Aeson as JSON
import qualified Data.ByteString.Lazy.Char8 as BL
import Data.IORef
import Data.Time (getCurrentTime)
import Data.Word (Word64)
import GHC.Clock (getMonotonicTimeNSec)
import Infrastructure.DB.RoleComposition
import Infrastructure.DB.RolePool (PoolState (..))
import Infrastructure.HTTP.Transport (AdmissionStats (..))
import Network.HTTP.Types (statusCode)
import Network.Wai
import System.IO (hFlush, stdout)

data RequestCounts = RequestCounts
  { started :: !Integer,
    completed :: !Integer,
    active :: !Int,
    success :: !Integer,
    rejected :: !Integer,
    unavailable :: !Integer,
    failed :: !Integer,
    other :: !Integer,
    aborted :: !Integer,
    latency10 :: !Integer,
    latency50 :: !Integer,
    latency100 :: !Integer,
    latency500 :: !Integer,
    latency1000 :: !Integer,
    latencyOver1000 :: !Integer
  }

newtype RequestMetrics = RequestMetrics (IORef RequestCounts)

newRequestMetrics :: IO RequestMetrics
newRequestMetrics = RequestMetrics <$> newIORef (RequestCounts 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0)

modifyCounts :: RequestMetrics -> (RequestCounts -> RequestCounts) -> IO ()
modifyCounts (RequestMetrics ref) action = atomicModifyIORef' ref (\value -> (action value, ()))

-- Callback latency includes response delivery callback, not browser receipt.
-- An exception/cancellation is counted and rethrown, never retried.
observeApplication :: RequestMetrics -> Application -> Application
observeApplication metrics application request respond = mask $ \restore -> do
  begin <- getMonotonicTimeNSec
  modifyCounts metrics (\value -> value {started = started value + 1, active = active value + 1})
  observed <- newIORef Nothing
  result <-
    try
      ( restore
          ( application
              request
              ( \response -> do
                  received <- respond response
                  writeIORef observed (Just (statusCode (responseStatus response)))
                  pure received
              )
          )
      )
  finish <- getMonotonicTimeNSec
  code <- readIORef observed
  let elapsed = if finish >= begin then finish - begin else 0
  modifyCounts metrics (finishRequest elapsed (either (const Nothing) (const code) (result :: Either SomeException ResponseReceived)))
  either throwIO pure result

finishRequest :: Word64 -> Maybe Int -> RequestCounts -> RequestCounts
finishRequest elapsed code before =
  let counted = before {active = max 0 (active before - 1)}
      ended = case code of
        Nothing -> counted {aborted = aborted counted + 1}
        Just responseCode ->
          let finished = counted {completed = completed counted + 1}
           in if responseCode >= 200 && responseCode < 300
                then finished {success = success finished + 1}
                else
                  if responseCode >= 400 && responseCode < 500
                    then finished {rejected = rejected finished + 1}
                    else
                      if responseCode == 503
                        then finished {unavailable = unavailable finished + 1}
                        else
                          if responseCode >= 500 && responseCode < 600
                            then finished {failed = failed finished + 1}
                            else finished {other = other finished + 1}
   in if elapsed <= 10000000
        then ended {latency10 = latency10 ended + 1}
        else
          if elapsed <= 50000000
            then ended {latency50 = latency50 ended + 1}
            else
              if elapsed <= 100000000
                then ended {latency100 = latency100 ended + 1}
                else
                  if elapsed <= 500000000
                    then ended {latency500 = latency500 ended + 1}
                    else
                      if elapsed <= 1000000000
                        then ended {latency1000 = latency1000 ended + 1}
                        else ended {latencyOver1000 = latencyOver1000 ended + 1}

countsValue :: RequestMetrics -> IO JSON.Value
countsValue (RequestMetrics ref) = do
  value <- readIORef ref
  pure $
    JSON.object
      [ "started" JSON..= started value,
        "completed" JSON..= completed value,
        "active" JSON..= active value,
        "2xx" JSON..= success value,
        "4xx" JSON..= rejected value,
        "503" JSON..= unavailable value,
        "other5xx" JSON..= failed value,
        "other" JSON..= other value,
        "aborted" JSON..= aborted value,
        "latencyBinsMs" JSON..= ([10, 50, 100, 500, 1000] :: [Int]),
        "latencyCounts" JSON..= [latency10 value, latency50 value, latency100 value, latency500 value, latency1000 value, latencyOver1000 value]
      ]

admissionValue :: AdmissionStats -> JSON.Value
admissionValue value =
  JSON.object
    [ "configured" JSON..= configuredPermits value,
      "active" JSON..= activePermits value,
      "peak" JSON..= peakPermits value,
      "admitted" JSON..= totalAdmitted value,
      "refused" JSON..= totalRefused value
    ]

laneValue :: RolePools -> LaneReadiness -> IO JSON.Value
laneValue pools observation = do
  state <- lanePoolState pools (readinessLane observation)
  pure $
    JSON.object
      [ "lane" JSON..= show (readinessLane observation),
        "health" JSON..= show (laneHealth observation),
        "ageMs" JSON..= observationAgeMillis observation,
        "workAvailable" JSON..= availableWork state,
        "workLeased" JSON..= leasedWork state,
        "workQuarantined" JSON..= quarantinedWork state,
        "probeLeased" JSON..= probeLeased state,
        "probeQuarantined" JSON..= probeQuarantined state
      ]

-- One scoped supervisor emits bounded snapshots; no DB probe, no public
-- metrics endpoint and no per-request log. Output is fixed-schema JSON.
withProductionObservability :: Int -> RolePools -> ReadinessMonitor -> RequestMetrics -> IO AdmissionStats -> RequestMetrics -> IO AdmissionStats -> IO a -> IO a
withProductionObservability intervalMs pools monitor entry entryAdmission archive archiveAdmission action = do
  previous <- newIORef Nothing
  let interval = max 1000 (min 60000 intervalMs) * 1000
      tick = do
        snapshot <- readinessSnapshot monitor
        prior <- atomicModifyIORef' previous (\old -> (Just (readinessStatus snapshot), old))
        entryStats <- countsValue entry
        archiveStats <- countsValue archive
        entryAdmit <- admissionValue <$> entryAdmission
        archiveAdmit <- admissionValue <$> archiveAdmission
        lanes <- traverse (laneValue pools) (laneReadiness snapshot)
        now <- getCurrentTime
        let status = readinessStatus snapshot
            alert = case (prior, status) of
              (Just Ready, Ready) -> ("none" :: String)
              (_, Ready) -> "ready"
              (Just priorStatus, currentStatus) | priorStatus == currentStatus -> "none"
              (_, NotReadyUnknown) -> "readiness_unknown"
              (_, NotReadyUnavailable) -> "readiness_unavailable"
        BL.putStrLn $
          JSON.encode $
            JSON.object
              [ "event" JSON..= ("production_stage_metrics_v1" :: String),
                "observedAt" JSON..= now,
                "readiness" JSON..= show status,
                "alert" JSON..= alert,
                "entry" JSON..= entryStats,
                "archive" JSON..= archiveStats,
                "entryAdmission" JSON..= entryAdmit,
                "archiveAdmission" JSON..= archiveAdmit,
                "lanes" JSON..= lanes
              ]
        hFlush stdout
  withAsync (forever (tick >> threadDelay interval)) $ \worker -> link worker >> action
