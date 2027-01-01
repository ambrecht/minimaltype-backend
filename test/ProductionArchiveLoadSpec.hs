{-# LANGUAGE OverloadedStrings #-}

-- Bounded measured workload on the exact disabled archive WAI composition.
-- All tenants/bytes/roles are marked disposable fixtures, never a shared host.
module ProductionArchiveLoadSpec
  ( productionArchiveLoadSpec,
    productionArchiveComparisonSpec,
    composition,
    roleCounts,
    within,
    waitFor,
    emit,
    WireStats (..),
    emptyWire,
    observeWire,
    wireIdle,
    ResourcePeak (..),
    withResourceSamples,
    emitEnvironment,
    rssKiB,
    workloadRowCounts,
  )
where

import Control.Concurrent (getNumCapabilities, threadDelay)
import Control.Concurrent.Async (link, wait, withAsync)
import Control.Concurrent.MVar
import Control.Exception (finally, mask)
import Control.Monad (forM_, unless)
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.Aeson as JSON
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (parseEither)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy.Char8 as BL
import Data.IORef
import Data.Int (Int64)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromJust, listToMaybe)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.Text.IO as TIO
import Data.UUID (UUID)
import Data.Version (showVersion)
import Database.PostgreSQL.Simple
import Infrastructure.DB.ConnectionUse (LeaseStats (..))
import Infrastructure.DB.RoleComposition
import Infrastructure.DB.RolePool (PoolState (leasedWork), PoolWaitStats (..), mkPoolWaitPolicy)
import Infrastructure.HTTP.ProductionArchiveKey
import Infrastructure.HTTP.ProductionArchiveTransport
import Infrastructure.HTTP.Transport (AdmissionStats (..))
import Modules.Sync.Cursor (mkCursorSecret)
import Modules.Writing.Domain
import qualified Network.Wai as Wai
import ProductionEntryHttpSpec (withLoopbackServer, withObservationFile)
import ProductionLabHarness
import qualified RoleReadinessSpec as ReadinessLab
import System.CPUTime (getCPUTime)
import System.Directory (doesFileExist)
import qualified System.Info as Info
import System.Process (callProcess)
import System.Timeout (timeout)
import Test.Hspec hiding (before, context, pending)
import Text.Printf (printf)
import Text.Read (readMaybe)

levels :: [Int]
levels = [1, 4, 10, 25, 50, 100]

lanes :: [RoleLane]
lanes = [ArchiveLane, BearerLane, EntryLane]

roleName :: RoleLane -> T.Text
roleName ArchiveLane = "mt_context_prod_app"
roleName BearerLane = "mt_context_prod_bearer"
roleName EntryLane = "mt_context_prod_entry"

owner :: Int -> AccountId
owner n = fromJust (mkAccountId (T.pack (printf "00000000-0000-4000-8000-%012d" (200000 + n))))

workloadSize :: Int -> Int
workloadSize n
  | n `mod` 25 == 0 = 262144
  | n `mod` 5 == 0 = 16384
  | otherwise = 1024

workloadText :: Int -> T.Text -> Int -> T.Text
workloadText n stage target =
  let prefix = "Synthetic concurrent HTTP author " <> T.pack (show n) <> " stage " <> stage <> " — e\x0301 文字 😀\r\n\0"
   in prefix <> T.replicate (target - B.length (TE.encodeUtf8 prefix)) "x"

workloadRequests :: Int -> [ArchiveRequest]
workloadRequests n =
  [ request number number (workloadText n (T.pack (show stage)) (workloadSize n))
    | (stage, level) <- zip [1 :: Int ..] levels,
      n <= level,
      let number = 260000 + stage * 1000 + n
  ]
    <> [request (269000 + n) (269000 + n) (workloadText n "fault" 1024) | n <= 2]

composition :: PoolComposition
composition =
  let plan lane capacity = fromJust (mkRolePlan (roleName lane) capacity (openRole (roleName lane)) (ReadinessLab.scopeProbe lane))
   in fromJust (mkPoolComposition 12 3 "mt_genesis_lab" (plan ArchiveLane 2) (plan BearerLane 1) (plan EntryLane 1))

within :: Int -> IO a -> IO a
within micros action = do
  result <- timeout micros action
  maybe (fail "synthetic measured workload synchronization deadline exceeded") pure result

waitFor :: Int -> IO Bool -> IO ()
waitFor micros condition = within micros loop
  where
    loop = do
      ready <- condition
      unless ready (threadDelay 5000 >> loop)

emit :: String -> JSON.Value -> IO ()
emit label value = putStrLn (label <> " " <> BL.unpack (JSON.encode value))

-- Actual WAI arrival, in-flight and response callback completion, not the
-- number of Python threads offered. No request/body/header is observed.
data WireStats = WireStats !Int !Int !Int !Int deriving (Eq, Show)

emptyWire :: WireStats
emptyWire = WireStats 0 0 0 0

observeWire :: MVar WireStats -> Wai.Application -> Wai.Application
observeWire meter application incoming respond = mask $ \restore -> do
  modifyMVar_ meter $ \(WireStats arrivals responseCount active peak) -> do
    let next = WireStats (arrivals + 1) responseCount (active + 1) (max peak (active + 1))
    next `seq` pure next
  let responded response = do
        result <- respond response
        modifyMVar_ meter $ \(WireStats arrivals responseCount active peak) -> do
          let next = WireStats arrivals (responseCount + 1) active peak
          next `seq` pure next
        pure result
      released = modifyMVar_ meter (\(WireStats arrivals responseCount active peak) -> pure $! WireStats arrivals responseCount (active - 1) peak)
  restore (application incoming responded) `finally` released

wireIdle :: MVar WireStats -> IO Bool
wireIdle meter = (\(WireStats _ _ active _) -> active == 0) <$> readMVar meter

-- Sampled lower bounds, never a claim of instantaneous server process peak.
data ResourcePeak = ResourcePeak !Int !Int ![Int] ![Int] !Int deriving (Eq, Show)

emptyResource :: ResourcePeak
emptyResource = ResourcePeak 0 0 [0, 0, 0] [0, 0, 0] 0

rssKiB :: IO Int
rssKiB = do
  status <- TIO.readFile "/proc/self/status"
  let field = [value | line <- T.lines status, [key, value, units] <- [T.words line], key == "VmRSS:", units == "kB"]
  case field of
    [value] -> maybe (fail "invalid isolated server RSS") pure (readMaybe (T.unpack value))
    _ -> fail "isolated server RSS not observed"

roleCounts :: Connection -> IO [Int]
roleCounts admin = do
  rows <- query_ admin "SELECT usename,count(*) FROM pg_stat_activity WHERE datname=current_database() AND backend_type='client backend' AND usename IN ('mt_context_prod_app','mt_context_prod_bearer','mt_context_prod_entry') GROUP BY usename" :: IO [(T.Text, Int)]
  pure [Map.findWithDefault 0 (roleName lane) (Map.fromList rows) | lane <- lanes]

withResourceSamples :: RolePools -> IO AdmissionStats -> IO a -> IO (a, ResourcePeak)
withResourceSamples pools admission action = withSyntheticAdmin $ \sampleAdmin -> do
  _ <- execute_ sampleAdmin "SET statement_timeout='2s'"
  peaks <- newIORef emptyResource
  let sample = do
        rss <- rssKiB
        roles <- roleCounts sampleAdmin
        work <- mapM (fmap leasedWork . lanePoolState pools) lanes
        active <- activePermits <$> admission
        atomicModifyIORef' peaks $ \(ResourcePeak count oldRss oldRoles oldWork oldActive) ->
          let next = ResourcePeak (count + 1) (max rss oldRss) (zipWith max roles oldRoles) (zipWith max work oldWork) (max active oldActive)
           in (next, ())
  stop <- newIORef False
  let loop = do
        stopping <- readIORef stop
        unless stopping (sample >> threadDelay 20000 >> loop)
  sample
  -- Cooperative stop and join after current bounded DB sample; never reuse
  -- the sampler connection after asynchronously interrupting its query.
  result <- withAsync loop $ \sampler -> (link sampler >> action) `finally` (writeIORef stop True >> wait sampler)
  sample
  peak <- readIORef peaks
  pure (result, peak)

optionalFile :: FilePath -> IO (Maybe T.Text)
optionalFile path = do
  exists <- doesFileExist path
  if exists then Just . T.strip <$> TIO.readFile path else pure Nothing

emitEnvironment :: Connection -> IO ()
emitEnvironment admin = do
  cpu <- TIO.readFile "/proc/cpuinfo"
  memory <- TIO.readFile "/proc/meminfo"
  capabilities <- getNumCapabilities
  cpuMax <- optionalFile "/sys/fs/cgroup/cpu.max"
  memoryMax <- optionalFile "/sys/fs/cgroup/memory.max"
  affinity <- TIO.readFile "/proc/self/status"
  pg <- query_ admin "SELECT current_setting('server_version'),current_setting('max_connections'),current_setting('shared_buffers'),current_setting('work_mem')" :: IO [(T.Text, T.Text, T.Text, T.Text)]
  let firstLine key value = listToMaybe (filter (T.isPrefixOf key) (T.lines value))
  (serverVersion, maxConnections, sharedBuffers, workMem) <- case pg of
    [actual] -> pure actual
    _ -> fail "missing isolated PostgreSQL configuration evidence"
  emit "GENESIS_HTTP_LOAD_ENV" $
    JSON.object
      [ "ghc" JSON..= (Info.compilerName <> " " <> showVersion Info.fullCompilerVersion),
        "rtsCapabilities" JSON..= capabilities,
        "architecture" JSON..= Info.arch,
        "os" JSON..= Info.os,
        "cpuModel" JSON..= firstLine "model name" cpu,
        "visibleProcessors" JSON..= length (filter (T.isPrefixOf "processor") (T.lines cpu)),
        "cpuAffinity" JSON..= firstLine "Cpus_allowed_list:" affinity,
        "memTotal" JSON..= firstLine "MemTotal:" memory,
        "cgroupCpuMax" JSON..= cpuMax,
        "cgroupMemoryMax" JSON..= memoryMax,
        "postgresql" JSON..= serverVersion,
        "labDbMaxConnections" JSON..= maxConnections,
        "labSharedBuffers" JSON..= sharedBuffers,
        "labWorkMem" JSON..= workMem,
        "localWork" JSON..= ([2, 1, 1] :: [Int]),
        "localReservedProbes" JSON..= (3 :: Int),
        "operationsReserve" JSON..= (3 :: Int),
        "applicationBudgetLimit" JSON..= (12 :: Int),
        "responseAdmission" JSON..= (2 :: Int),
        "sampleIntervalMs" JSON..= (20 :: Int)
      ]

data ClientSummary = ClientSummary
  { offered :: Int,
    completed :: Int,
    successful :: Int,
    unavailable :: Int,
    transportErrors :: Int,
    unexpected :: Int,
    logicalOperations :: Int,
    peakClientInFlight :: Int,
    durationMs :: Double,
    retryOwners :: [Int]
  }

parseClient :: JSON.Value -> IO ClientSummary
parseClient value = either (const (fail "invalid isolated workload metrics")) pure $ flip parseEither value $ JSON.withObject "workload metrics" $ \o ->
  ClientSummary <$> o JSON..: "offered" <*> o JSON..: "completed" <*> o JSON..: "success" <*> o JSON..: "unavailable" <*> o JSON..: "transportErrors" <*> o JSON..: "unexpected" <*> o JSON..: "logicalOperations" <*> o JSON..: "peakClientInFlight" <*> o JSON..: "durationMs" <*> o JSON..: "retryOwners"

-- Only explicit known aggregate keys from the trusted driver are published;
-- private synthetic retry indices are excluded as well as payloads/tokens.
aggregateClient :: JSON.Value -> JSON.Value
aggregateClient (JSON.Object fields) = JSON.Object (KM.filterWithKey (\key _ -> key `elem` allowed) fields)
  where
    allowed = ["schemaVersion", "stage", "operation", "mode", "logicalOperations", "offered", "completed", "success", "unavailable", "transportErrors", "unexpected", "durationMs", "peakClientInFlight", "statusCounts", "targetOriginalBytesDistribution", "requestBodyBytes", "responseBodyBytes", "latencyMs", "connectMs", "ratesPerSecond", "pythonVersion"]
aggregateClient _ = JSON.Null

measurePhase :: RolePools -> IO AdmissionStats -> MVar WireStats -> Int -> FilePath -> String -> Int -> Int -> String -> IO ClientSummary
measurePhase pools admission meter port report mode stage users operation =
  measurePhaseWith Nothing pools admission meter port report mode stage users operation

-- A/B observer accompanies only explicitly measured valid read/account.
-- Each admitted request obtains at most one bearer and one archive lease;
-- terminal Busy/Unavailable/Closed produce 503, exceptions are not assumed
-- to correspond one-for-one to HTTP responses and remain in the residual.
data ComparisonMeter = ComparisonMeter T.Text Int (IO LeaseStats) (IO LeaseStats)

leaseDelta :: LeaseStats -> LeaseStats -> [Integer]
leaseDelta earlier later = zipWith (-) (values later) (values earlier)
  where
    values stats = [leaseUsed stats, leaseBusy stats, leaseUnavailable stats, leaseClosed stats, leaseExceptions stats]

waitDelta :: PoolWaitStats -> PoolWaitStats -> [Integer]
waitDelta earlier later = zipWith (-) (values later) (values earlier)
  where
    values stats = [waitEnqueued stats, waitGranted stats, waitFull stats, waitExpired stats, waitCancelled stats, waitClosed stats, waitUnavailable stats]

measurePhaseWith :: Maybe ComparisonMeter -> RolePools -> IO AdmissionStats -> MVar WireStats -> Int -> FilePath -> String -> Int -> Int -> String -> IO ClientSummary
measurePhaseWith comparison pools admission meter port report mode stage users operation = do
  waitFor 5000000 (wireIdle meter)
  modifyMVar_ meter (const (pure emptyWire))
  beforeAdmission <- admission
  activePermits beforeAdmission `shouldBe` 0
  comparisonBefore <- traverse (\(ComparisonMeter _ _ bearer archive) -> (,,) <$> bearer <*> archive <*> bearerWaitStats pools) comparison
  cpuStart <- getCPUTime
  (_, ResourcePeak samples rss roles work sampledAdmission) <-
    withResourceSamples pools admission $
      callProcess "python3" ["test/prod-archive-load.py", show port, maybe mode (const ("compare-" <> mode)) comparison, show stage, show users, operation, report]
  cpuEnd <- getCPUTime
  waitFor 5000000 (wireIdle meter)
  waitFor 5000000 ((== 0) . activePermits <$> admission)
  afterAdmission <- admission
  WireStats arrivals responses idle peakWire <- readMVar meter
  let admitted = totalAdmitted afterAdmission - totalAdmitted beforeAdmission
      refused = totalRefused afterAdmission - totalRefused beforeAdmission
  raw <- B.readFile report
  value <- either (const (fail "invalid isolated workload metric JSON")) pure (JSON.eitherDecodeStrict' raw)
  summary <- parseClient value
  let admittedRate = fromIntegral admitted * 1000 / max 0.001 (durationMs summary) :: Double
  extra <- case (comparison, comparisonBefore) of
    (Just (ComparisonMeter variant repetition bearer archive), Just (oldBearer, oldArchive, oldQueue)) -> do
      b <- leaseDelta oldBearer <$> bearer
      a <- leaseDelta oldArchive <$> archive
      q <- waitDelta oldQueue <$> bearerWaitStats pools
      let terminal decisions = sum (take 3 (drop 1 decisions))
          residual = toInteger (unavailable summary) - refused - terminal b - terminal a
      all (>= 0) (b <> a <> q) `shouldBe` True
      sum b `shouldBe` admitted
      case (b, a) of
        (bearerUsed : _, archiveUsed : _) -> do
          sum a `shouldSatisfy` (<= bearerUsed)
          archiveUsed `shouldSatisfy` (>= toInteger (successful summary))
        _ -> fail "invalid comparison lease counters"
      residual `shouldSatisfy` (>= 0)
      case q of
        [enqueued, granted, _, expired, cancelled, closed, unavailableWait] -> enqueued `shouldBe` granted + expired + cancelled + closed + unavailableWait
        _ -> fail "invalid comparison queue counters"
      if variant == "fail_fast" then q `shouldBe` replicate 7 0 else pure ()
      pure ["variant" JSON..= variant, "repetition" JSON..= repetition, "bearerLeaseUsedBusyUnavailableClosedException" JSON..= b, "archiveLeaseUsedBusyUnavailableClosedException" JSON..= a, "bearerQueueEnqueuedGrantedFullExpiredCancelledClosedUnavailable" JSON..= q, "residual503AfterAdmissionAndTerminalLeaseResults" JSON..= residual]
    (Nothing, Nothing) -> pure []
    _ -> fail "missing comparison metric baseline"
  emit (maybe "GENESIS_HTTP_LOAD" (const "GENESIS_HTTP_COMPARE") comparison) $
    JSON.object $
      [ "client" JSON..= aggregateClient value,
        "admitted" JSON..= admitted,
        "admissionRefused" JSON..= refused,
        "admittedPerSecond" JSON..= admittedRate,
        "lifetimeAdmissionPeak" JSON..= peakPermits afterAdmission,
        "waiArrivals" JSON..= arrivals,
        "waiResponseCallbacksCompleted" JSON..= responses,
        "peakWaiInFlight" JSON..= peakWire,
        "resourceSampleCount" JSON..= samples,
        "sampledServerPeakRssKiB" JSON..= rss,
        "sampledRolePidPeaksArchiveBearerEntry" JSON..= roles,
        "sampledLeasedWorkPeaksArchiveBearerEntry" JSON..= work,
        "sampledAdmissionPeak" JSON..= sampledAdmission,
        "serverCpuMillisIncludingSamplingAndDriverStartup" JSON..= (fromIntegral (cpuEnd - cpuStart) / 1e9 :: Double)
      ]
        <> extra
  offered summary `shouldBe` completed summary + transportErrors summary
  offered summary `shouldBe` successful summary + unavailable summary + transportErrors summary + unexpected summary
  transportErrors summary `shouldBe` 0
  unexpected summary `shouldBe` 0
  arrivals `shouldBe` offered summary
  responses `shouldBe` completed summary
  admitted + refused `shouldBe` toInteger arrivals
  refused `shouldSatisfy` (<= toInteger (unavailable summary))
  toInteger (successful summary) `shouldSatisfy` (<= admitted)
  idle `shouldBe` 0
  peakWire `shouldSatisfy` (<= arrivals)
  peakClientInFlight summary `shouldSatisfy` (<= offered summary)
  peakPermits afterAdmission `shouldSatisfy` (<= 2)
  samples `shouldSatisfy` (>= 2)
  rss `shouldSatisfy` (> 0)
  and (zipWith (<=) roles [3, 2, 1]) `shouldBe` True
  and (zipWith (<=) work [2, 1, 0]) `shouldBe` True
  durationMs summary `shouldSatisfy` (> 0)
  pure summary

runRamp :: RolePools -> IO AdmissionStats -> MVar WireStats -> Int -> IO ()
runRamp pools admission meter port = withObservationFile $ \report -> do
  callProcess "python3" ["test/prod-archive-load.py", show port, "warmup"]
  forM_ (zip [1 ..] levels) $ \(stage, users) -> forM_ ["archive", "read", "sync"] $ \operation -> do
    primary <- measurePhase pools admission meter port report "primary" stage users operation
    logicalOperations primary `shouldBe` users
    offered primary `shouldBe` users
    length (retryOwners primary) `shouldBe` users - successful primary
    if null (retryOwners primary)
      then emit "GENESIS_HTTP_LOAD_RECOVERY_SKIPPED" (JSON.object ["stage" JSON..= stage, "operation" JSON..= operation, "reason" JSON..= ("no_rejected_attempt" :: T.Text)])
      else do
        recovery <- measurePhase pools admission meter port report "recovery" stage users operation
        logicalOperations recovery `shouldBe` length (retryOwners primary)
        successful recovery `shouldBe` logicalOperations recovery
        null (retryOwners recovery) `shouldBe` True
        offered recovery `shouldSatisfy` (<= logicalOperations recovery * 3)
        offered recovery `shouldSatisfy` (>= logicalOperations recovery)
  callProcess "python3" ["test/prod-archive-load.py", show port, "foreign"]

-- Two repetitions of identical read/account operations against the same
-- pools/data, alternating which app is first per stage/repetition/op.
-- Explicit serial retries stay outside primary phase distributions.
runComparison :: RolePools -> [(T.Text, Int, IO AdmissionStats, MVar WireStats, IO LeaseStats, IO LeaseStats)] -> IO ()
runComparison pools variants = withObservationFile $ \report -> do
  forM_ variants $ \(_, port, _, _, _, _) -> callProcess "python3" ["test/prod-archive-load.py", show port, "compare-warmup"]
  forM_ [1, 2] $ \repetition -> forM_ (zip [1 ..] levels) $ \(stage, users) -> forM_ (zip [0 :: Int ..] ["account", "read"]) $ \(opIndex, operation) -> do
    let ordered = if even (repetition + stage + opIndex) then variants else reverse variants
    forM_ ordered $ \(variant, port, admission, meter, bearer, archive) -> do
      let observed = Just (ComparisonMeter variant repetition bearer archive)
      primary <- measurePhaseWith observed pools admission meter port report "primary" stage users operation
      logicalOperations primary `shouldBe` users
      offered primary `shouldBe` users
      length (retryOwners primary) `shouldBe` users - successful primary
      unless (null (retryOwners primary)) $ do
        recovery <- measurePhaseWith observed pools admission meter port report "recovery" stage users operation
        logicalOperations recovery `shouldBe` length (retryOwners primary)
        successful recovery `shouldBe` logicalOperations recovery
        null (retryOwners recovery) `shouldBe` True
        offered recovery `shouldSatisfy` (<= logicalOperations recovery * 3)
        offered recovery `shouldSatisfy` (>= logicalOperations recovery)
  forM_ variants $ \(_, port, _, _, _, _) -> callProcess "python3" ["test/prod-archive-load.py", show port, "foreign"]

-- Whole synthetic table fingerprints, including every prior 027 row.
readOnlyHashes :: Connection -> IO [[Only T.Text]]
readOnlyHashes admin =
  traverse
    (query_ admin)
    [ "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.originals t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.session_state t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,operation_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.operation_receipts t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,seq),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.changes t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.accounts t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.auth_sessions t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.prod_session_grants t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY credential_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.prod_credentials t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.alpha_session_grants t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,entitlement),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.entitlements t"
    ]

counts :: Connection -> Int -> IO (Int64, Int64, Int64, Int64)
counts admin n = do
  rows <- query admin "SELECT sync_seq,(SELECT count(*) FROM genesis.originals WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.operation_receipts WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.changes WHERE owner_id=a.owner_id) FROM genesis.accounts a WHERE owner_id=?" (Only (accountUUID (owner n))) :: IO [(Int64, Int64, Int64, Int64)]
  case rows of
    [actual] -> pure actual
    _ -> fail "missing measured synthetic owner"

retainedHashes :: Connection -> IO [[Only T.Text]]
retainedHashes admin =
  traverse
    (query_ admin)
    [ "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.originals t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.session_state t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,operation_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.operation_receipts t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,seq),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.changes t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.accounts t WHERE owner_id NOT BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.auth_sessions t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.prod_session_grants t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY credential_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.prod_credentials t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.alpha_session_grants t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,entitlement),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.entitlements t"
    ]

verifyStored :: Connection -> Int -> (Int64, Int64, Int64, Int64) -> Expectation
verifyStored admin n (beforeSeq, beforeOriginals, beforeReceipts, beforeChanges) = do
  let requests = workloadRequests n
      added = fromIntegral (length requests)
  counts admin n `shouldReturn` (beforeSeq + added, beforeOriginals + added, beforeReceipts + added, beforeChanges + added)
  rows <- query admin "SELECT o.session_id,r.operation_id,o.original_utf8,encode(o.original_sha256,'hex'),o.archive_seq,c.seq,r.kind,c.kind,c.resource_revision, r.change_seq=o.archive_seq AND r.receipt = jsonb_build_object('accountId',r.owner_id::text,'sessionId',r.session_id::text,'operationId',r.operation_id::text,'schemaVersion',1,'textSha256',encode(o.original_sha256,'hex'),'completedAt',to_char(o.completed_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.MS\"Z\"'),'originalRevision','1','changeSequence',r.change_seq::text,'result','archived') FROM genesis.originals o JOIN genesis.operation_receipts r USING(owner_id,session_id) JOIN genesis.changes c USING(owner_id,session_id) WHERE o.owner_id=? AND o.session_id BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999' ORDER BY o.archive_seq" (Only (accountUUID (owner n))) :: IO [(UUID, UUID, B.ByteString, T.Text, Int64, Int64, T.Text, T.Text, Int64, Bool)]
  let expected seqNo req =
        let bytes = originalBytes (arOriginal req)
            digest = T.pack (show (hash bytes :: Digest SHA256))
         in (sessionUUID (arSession req), operationUUID (arOperation req), bytes, digest, seqNo, seqNo, "archive", "archived", 1, True)
  rows `shouldBe` zipWith expected [beforeSeq + 1 ..] requests
  states <- query admin "SELECT session_id,revision,status,metadata_version,trashed_at IS NULL AND title IS NULL AND cardinality(tags)=0 AND extensions='{}'::jsonb FROM genesis.session_state WHERE owner_id=? AND session_id BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999' ORDER BY session_id" (Only (accountUUID (owner n))) :: IO [(UUID, Int64, T.Text, Int, Bool)]
  states `shouldBe` map (\req -> (sessionUUID (arSession req), 1, "draft", 1, True)) requests

-- Actual owner row held by a guarded synthetic administrator. Positively
-- observe exact restricted app PID and actual blocking PID chain. Test one
-- lock deadline, then one real termination, with neighbor/readiness HTTP
-- while the target remains in flight. No generic backend termination.
runFault :: Connection -> Int -> Int -> IO ()
runFault admin port n = do
  prior <- counts admin n
  let target = accountUUID (owner n)
      targetSession = sessionUUID (arSession (last (workloadRequests n)))
  withObservationFile $ \marker -> do
    withTransaction admin $ do
      (query admin "SELECT owner_id FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only target) :: IO [Only UUID]) `shouldReturn` [Only target]
      holderRows <- query_ admin "SELECT pg_backend_pid()" :: IO [Only Int]
      holder <- case holderRows of
        [Only actual] -> pure actual
        _ -> fail "missing guarded owner lock holder"
      withSyntheticAdmin $ \observer -> withAsync (callProcess "python3" ["test/prod-archive-load.py", show port, "fault", show n, marker]) $ \client -> do
        let blocked = query observer "SELECT pid FROM pg_stat_activity WHERE datname=current_database() AND usename='mt_context_prod_app' AND backend_type='client backend' AND wait_event_type='Lock' AND ?=ANY(pg_blocking_pids(pid))" (Only holder) :: IO [Only Int]
        let awaitBlocked = do
              rows <- blocked
              case rows of
                [Only pid] -> pure pid
                [] -> threadDelay 5000 >> awaitBlocked
                _ -> fail "ambiguous synthetic blocked role PID"
        waited <- within 10000000 awaitBlocked
        B.appendFile marker "blocked\n"
        waitFor 800000 (elem "neighbor-done" . B.split 10 <$> B.readFile marker)
        if n == 2
          then do
            blocked `shouldReturn` [Only waited]
            (query observer "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname=current_database() AND usename='mt_context_prod_app' AND backend_type='client backend' AND pid=? AND wait_event_type='Lock' AND ?=ANY(pg_blocking_pids(pid))" (waited, holder) :: IO [Only Bool]) `shouldReturn` [Only True]
          else pure ()
        within 5000000 (wait client)
      counts admin n `shouldReturn` prior
      absent <- query admin "SELECT (SELECT count(*) FROM genesis.originals WHERE owner_id=? AND session_id=?),(SELECT count(*) FROM genesis.session_state WHERE owner_id=? AND session_id=?),(SELECT count(*) FROM genesis.operation_receipts WHERE owner_id=? AND session_id=?),(SELECT count(*) FROM genesis.changes WHERE owner_id=? AND session_id=?)" (target, targetSession, target, targetSession, target, targetSession, target, targetSession) :: IO [(Int64, Int64, Int64, Int64)]
      absent `shouldBe` [(0, 0, 0, 0)]
    callProcess "python3" ["test/prod-archive-load.py", show port, "fault-retry", show n]

workloadRowCounts :: Connection -> IO [(Int64, Int64, Int64, Int64)]
workloadRowCounts admin = query_ admin "SELECT (SELECT count(*) FROM genesis.originals WHERE session_id BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999'),(SELECT count(*) FROM genesis.session_state WHERE session_id BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999'),(SELECT count(*) FROM genesis.operation_receipts WHERE session_id BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999'),(SELECT count(*) FROM genesis.changes WHERE session_id BETWEEN '00000000-0000-4000-8000-000000260000' AND '00000000-0000-4000-8000-000000269999')"

productionArchiveLoadSpec :: Spec
productionArchiveLoadSpec =
  it "measures fixed-budget real HTTP offered workload across 100 synthetic owners, backpressure, independent integrity and fault recovery" $
    withSyntheticAdmin $ \admin -> do
      waitFor 5000000 ((== [0, 0, 0]) <$> roleCounts admin)
      -- Explicit disjoint fixture range, never count a prior synthetic row
      -- as a measured workload result or exclude it from retained hashes.
      workloadRowCounts admin `shouldReturn` [(0, 0, 0, 0)]
      baselines <- mapM (counts admin) [1 .. 100]
      retainedBefore <- retainedHashes admin
      emitEnvironment admin
      let key = fromJust (mkArchiveServiceKey "archive-lab" (B.replicate 64 99))
          limits = fromJust (mkArchiveLimits 3700000 3800000)
          cursor = fromJust (mkCursorSecret (B.replicate 32 73))
          policy = fromJust (mkReadinessPolicy 150 1000)
      withRoleComposition composition $ \pools -> withReadinessMonitor policy pools $ \monitor -> do
        waitFor 5000000 ((== Ready) . readinessStatus <$> readinessSnapshot monitor)
        (application, admission) <- productionArchiveApplicationObserved key limits pools monitor cursor
        meter <- newMVar emptyWire
        withLoopbackServer (observeWire meter application) $ \port -> do
          runRamp pools admission meter port
          runFault admin port 1
          runFault admin port 2
      forM_ (zip [1 .. 100] baselines) (uncurry (verifyStored admin))
      retainedHashes admin >>= (`shouldBe` retainedBefore)
      workloadRowCounts admin `shouldReturn` [(192, 192, 192, 192)]
      waitFor 5000000 ((== [0, 0, 0]) <$> roleCounts admin)
      putStrLn "PASS independent 100 synthetic production authors, 190 ramp +2 fault exact originals/receipts/changes, retained hashes, no extra rows/role backends"

productionArchiveComparisonSpec :: Spec
productionArchiveComparisonSpec =
  it "compares fail-fast and one bounded bearer FIFO on repeated identical read-only HTTP ramps with aggregate role outcomes" $
    withSyntheticAdmin $ \admin -> do
      waitFor 5000000 ((== [0, 0, 0]) <$> roleCounts admin)
      workloadRowCounts admin `shouldReturn` [(192, 192, 192, 192)]
      before <- readOnlyHashes admin
      emitEnvironment admin
      let key = fromJust (mkArchiveServiceKey "archive-lab" (B.replicate 64 99))
          limits = fromJust (mkArchiveLimits 3700000 3800000)
          cursor = fromJust (mkCursorSecret (B.replicate 32 73))
          readinessPolicy = fromJust (mkReadinessPolicy 150 1000)
          fifoPolicy = fromJust (mkPoolWaitPolicy 100)
      withRoleComposition composition $ \pools -> withReadinessMonitor readinessPolicy pools $ \monitor -> do
        waitFor 5000000 ((== Ready) . readinessStatus <$> readinessSnapshot monitor)
        (fast, fastAdmission, fastBearer, fastArchive) <- productionArchiveApplicationComparison Nothing key limits pools monitor cursor
        (fifo, fifoAdmission, fifoBearer, fifoArchive) <- productionArchiveApplicationComparison (Just fifoPolicy) key limits pools monitor cursor
        fastMeter <- newMVar emptyWire
        fifoMeter <- newMVar emptyWire
        withLoopbackServer (observeWire fastMeter fast) $ \fastPort ->
          withLoopbackServer (observeWire fifoMeter fifo) $ \fifoPort ->
            runComparison pools [("fail_fast", fastPort, fastAdmission, fastMeter, fastBearer, fastArchive), ("fifo_100ms", fifoPort, fifoAdmission, fifoMeter, fifoBearer, fifoArchive)]
      readOnlyHashes admin `shouldReturn` before
      workloadRowCounts admin `shouldReturn` [(192, 192, 192, 192)]
      waitFor 5000000 ((== [0, 0, 0]) <$> roleCounts admin)
      putStrLn "PASS two repeated same-data read/account ramps per variant, exact unchanged synthetic tables and zero role backends"
