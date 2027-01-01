{-# LANGUAGE OverloadedStrings #-}

-- Ordered marked synthetic lab only; uses the retained 027/028 dataset.
-- Sustained paced arrivals do not imply hosted capacity or production SLA.
module ProductionArchivePacedSpec (productionArchivePacedSpec) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, wait, withAsync)
import Control.Concurrent.MVar
import Control.Exception (finally)
import Control.Monad (forM_, unless)
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.Aeson as JSON
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as BL
import Data.IORef
import Data.Int (Int64)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromJust)
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.UUID (UUID)
import Data.Version (showVersion)
import Database.PostgreSQL.Simple
import Infrastructure.DB.ConnectionUse (LeaseStats (..))
import Infrastructure.DB.RoleComposition
import Infrastructure.DB.RolePool (PoolWaitAgeStats (..), PoolWaitStats (..), mkPoolWaitPolicy)
import Infrastructure.HTTP.ProductionArchiveKey
import Infrastructure.HTTP.ProductionArchiveTransport
import Infrastructure.HTTP.Transport (AdmissionStats (..))
import Modules.Sync.Cursor (mkCursorSecret)
import qualified ProductionArchiveLoadSpec as LoadLab
import ProductionEntryHttpSpec (withLoopbackServer, withObservationFile)
import ProductionLabHarness
import System.CPUTime (getCPUTime)
import qualified System.Info as Info
import System.Process (callProcess)
import Test.Hspec hiding (before, context, pending)
import Text.Printf (printf)

rates :: [Int]
rates = [5, 20, 60]

windowSeconds :: Int
windowSeconds = 8

data Arm = Arm Int T.Text Int Int (IO AdmissionStats) (MVar LoadLab.WireStats) (IO LeaseStats) (IO LeaseStats)

armNumber :: Arm -> Int
armNumber (Arm number _ _ _ _ _ _ _) = number

ownerId :: Int -> AccountId
ownerId n = fromJust (mkAccountId (T.pack (printf "00000000-0000-4000-8000-%012d" (200000 + n))))

sessionId :: Int -> SessionId
sessionId n = fromJust (mkSessionId (T.pack (printf "00000000-0000-4000-8000-%012d" n)))

operationId :: Int -> OperationId
operationId n = fromJust (mkOperationId (T.pack (printf "11111111-1111-4111-8111-%012d" n)))

numberFor :: Int -> Int -> Int -> Int
numberFor arm stage index = 280000 + arm * 2000 + stage * 500 + index

operationFor :: Int -> T.Text
operationFor index = case index `mod` 3 of
  0 -> "archive"
  1 -> "read"
  _ -> "sync"

expectedBytes :: Int -> Int -> Int -> B.ByteString
expectedBytes arm stage index =
  let n = index `mod` 100 + 1
      target
        | n `mod` 25 == 0 = 262144
        | n `mod` 5 == 0 = 16384
        | otherwise = 1024
      prefix = TE.encodeUtf8 ("Synthetic paced HTTP author " <> T.pack (show n) <> " arm " <> T.pack (show arm) <> " stage " <> T.pack (show stage) <> " index " <> T.pack (show index) <> " — e\x0301 文字 😀\r\n\0")
   in prefix <> B.replicate (target - B.length prefix) 120

data Logical = Logical
  { logicalIndex :: Int,
    logicalOperation :: T.Text,
    logicalAttempts :: Int,
    logicalSentAttempts :: Int,
    logicalAcknowledged :: Bool,
    logicalWithinDeadline :: Bool,
    logicalFirstSuccess :: Bool,
    logicalFirstWithinDeadline :: Bool,
    logicalTerminal :: T.Text
  }
  deriving (Eq, Show)

parseLogical :: JSON.Value -> Parser Logical
parseLogical = JSON.withObject "private synthetic logical arrival" $ \o ->
  Logical <$> o JSON..: "index" <*> o JSON..: "operation" <*> o JSON..: "attempts" <*> o JSON..: "sentAttempts" <*> o JSON..: "acknowledged" <*> o JSON..: "withinDeadline" <*> o JSON..: "firstSuccess" <*> o JSON..: "firstWithinDeadline" <*> o JSON..: "terminal"

data Totals = Totals
  { plannedCount :: Int,
    launchedCount :: Int,
    droppedLateCount :: Int,
    droppedNoWorkerCount :: Int,
    expiredBeforeAttemptCount :: Int,
    attemptedLogicalCount :: Int,
    sentLogicalCount :: Int,
    acknowledgedCount :: Int,
    withinDeadlineCount :: Int,
    lateAcknowledgedCount :: Int,
    firstSuccessCount :: Int,
    firstWithinDeadlineCount :: Int,
    attemptCount :: Int,
    sentAttemptCount :: Int,
    connectNoSendCount :: Int,
    retryCount :: Int,
    failedLogicalCount :: Int,
    successAttempts :: Int,
    unavailableAttempts :: Int,
    transportAttempts :: Int,
    unexpectedAttempts :: Int,
    deadlineBeforeSendAttempts :: Int
  }

parseTotals :: JSON.Value -> Parser Totals
parseTotals = JSON.withObject "paced aggregate counts" $ \o -> do
  outcomes <- o JSON..: "attemptOutcomes"
  JSON.withObject "paced attempt outcomes" (\a -> Totals <$> o JSON..: "planned" <*> o JSON..: "launched" <*> o JSON..: "droppedLate" <*> o JSON..: "droppedNoWorker" <*> o JSON..: "expiredBeforeAttempt" <*> o JSON..: "attemptedLogical" <*> o JSON..: "sentLogical" <*> o JSON..: "acknowledged" <*> o JSON..: "withinDeadline" <*> o JSON..: "lateAcknowledged" <*> o JSON..: "firstSuccess" <*> o JSON..: "firstWithinDeadline" <*> o JSON..: "attempts" <*> o JSON..: "sentAttempts" <*> o JSON..: "connectNoSendAttempts" <*> o JSON..: "retries" <*> o JSON..: "failedLogical" <*> a JSON..: "success" <*> a JSON..: "503" <*> a JSON..: "transport_error" <*> a JSON..: "unexpected_status" <*> a JSON..: "deadline_before_send") outcomes

parseReport :: JSON.Value -> Parser (JSON.Value, Totals, [(T.Text, Totals)], [Logical], Int, Int)
parseReport = JSON.withObject "paced private report" $ \o -> do
  summary <- o JSON..: "summary"
  rows <- o JSON..: "logical" >>= mapM parseLogical
  JSON.withObject
    "paced summary"
    ( \s -> do
        total <- s JSON..: "total" >>= parseTotals
        perOp <- s JSON..: "perOperation"
        operations <- JSON.withObject "paced operations" (\groups -> sequence [(,) "archive" <$> (groups JSON..: "archive" >>= parseTotals), (,) "read" <$> (groups JSON..: "read" >>= parseTotals), (,) "sync" <$> (groups JSON..: "sync" >>= parseTotals)]) perOp
        workerPeak <- s JSON..: "peakDriverWorkers"
        clientPeak <- s JSON..: "peakClientRequests"
        pure (summary, total, operations, rows, workerPeak, clientPeak)
    )
    summary

verifyTotals :: [Logical] -> Totals -> Expectation
verifyTotals rows total = do
  plannedCount total `shouldBe` length rows
  let select predicate = length (filter predicate rows)
      isTerminal name row = logicalTerminal row == name
  droppedLateCount total `shouldBe` select (isTerminal "driver_late")
  droppedNoWorkerCount total `shouldBe` select (isTerminal "driver_no_worker")
  expiredBeforeAttemptCount total `shouldBe` select (isTerminal "expired_before_attempt")
  launchedCount total `shouldBe` length rows - droppedLateCount total - droppedNoWorkerCount total
  attemptedLogicalCount total `shouldBe` select ((> 0) . logicalAttempts)
  sentLogicalCount total `shouldBe` select ((> 0) . logicalSentAttempts)
  launchedCount total `shouldBe` attemptedLogicalCount total + expiredBeforeAttemptCount total
  acknowledgedCount total `shouldBe` select logicalAcknowledged
  withinDeadlineCount total `shouldBe` select logicalWithinDeadline
  lateAcknowledgedCount total `shouldBe` acknowledgedCount total - withinDeadlineCount total
  attemptCount total `shouldBe` sum (map logicalAttempts rows)
  sentAttemptCount total `shouldBe` sum (map logicalSentAttempts rows)
  attemptCount total `shouldBe` sentAttemptCount total + connectNoSendCount total + deadlineBeforeSendAttempts total
  connectNoSendCount total `shouldSatisfy` (<= transportAttempts total)
  retryCount total `shouldBe` attemptCount total - attemptedLogicalCount total
  failedLogicalCount total `shouldBe` attemptedLogicalCount total - acknowledgedCount total
  successAttempts total `shouldBe` acknowledgedCount total
  attemptCount total `shouldBe` successAttempts total + unavailableAttempts total + transportAttempts total + unexpectedAttempts total + deadlineBeforeSendAttempts total
  unexpectedAttempts total `shouldBe` 0
  firstSuccessCount total `shouldBe` select logicalFirstSuccess
  firstWithinDeadlineCount total `shouldBe` select logicalFirstWithinDeadline
  firstSuccessCount total `shouldSatisfy` (<= acknowledgedCount total)
  firstWithinDeadlineCount total `shouldSatisfy` (<= min (firstSuccessCount total) (withinDeadlineCount total))

verifyLogical :: Int -> Int -> [Logical] -> Expectation
verifyLogical maximumAttempts count rows = do
  map logicalIndex rows `shouldBe` [0 .. count - 1]
  forM_ rows $ \row -> do
    logicalOperation row `shouldBe` operationFor (logicalIndex row)
    logicalAttempts row `shouldSatisfy` (\n -> n >= 0 && n <= maximumAttempts)
    logicalSentAttempts row `shouldSatisfy` (\n -> n >= 0 && n <= logicalAttempts row)
    unless (logicalAcknowledged row) $ do
      logicalWithinDeadline row `shouldBe` False
      logicalFirstSuccess row `shouldBe` False
    unless (logicalFirstSuccess row) (logicalFirstWithinDeadline row `shouldBe` False)
    case logicalTerminal row of
      "driver_late" -> noAttempt row
      "driver_no_worker" -> noAttempt row
      "expired_before_attempt" -> noAttempt row
      "acknowledged" -> do
        logicalAcknowledged row `shouldBe` True
        logicalSentAttempts row `shouldSatisfy` (> 0)
      "failed" -> do logicalAcknowledged row `shouldBe` False; logicalAttempts row `shouldSatisfy` (> 0)
      _ -> expectationFailure "invalid paced terminal classification"
  where
    noAttempt row = do logicalAttempts row `shouldBe` 0; logicalAcknowledged row `shouldBe` False

leaseDelta :: LeaseStats -> LeaseStats -> [Integer]
leaseDelta earlier later = zipWith (-) (values later) (values earlier)
  where
    values stats = [leaseUsed stats, leaseBusy stats, leaseUnavailable stats, leaseClosed stats, leaseExceptions stats]

queueDelta :: PoolWaitStats -> PoolWaitStats -> [Integer]
queueDelta earlier later = zipWith (-) (values later) (values earlier)
  where
    values stats = [waitEnqueued stats, waitGranted stats, waitFull stats, waitExpired stats, waitCancelled stats, waitClosed stats, waitUnavailable stats]

ageDelta :: PoolWaitAgeStats -> PoolWaitAgeStats -> [Integer]
ageDelta earlier later = zipWith (-) (values later) (values earlier)
  where
    values stats = [waitAgeSamples stats, waitAgeTotalNanos stats, waitAgeUpTo1ms stats, waitAgeUpTo5ms stats, waitAgeUpTo10ms stats, waitAgeUpTo25ms stats, waitAgeUpTo50ms stats, waitAgeUpTo100ms stats, waitAgeOver100ms stats]

-- Pure monotonic readiness observation; no SQL/probe callback fanout.
withReadinessSamples :: ReadinessMonitor -> IO a -> IO (a, [Int])
withReadinessSamples monitor action = do
  counts <- newIORef (0, 0, 0 :: Int)
  stopped <- newIORef False
  let sample = do
        status <- readinessStatus <$> readinessSnapshot monitor
        atomicModifyIORef' counts $ \(healthy, unknown, unavailable) ->
          ((case status of Ready -> (healthy + 1, unknown, unavailable); NotReadyUnknown -> (healthy, unknown + 1, unavailable); NotReadyUnavailable -> (healthy, unknown, unavailable + 1)), ())
      loop = do
        stopping <- readIORef stopped
        unless stopping (sample >> threadDelay 100000 >> loop)
  sample
  result <- withAsync loop $ \sampler -> (link sampler >> action) `finally` (writeIORef stopped True >> wait sampler)
  sample
  (healthy, unknown, unavailable) <- readIORef counts
  pure (result, [healthy, unknown, unavailable])

ownerSequences :: Connection -> IO (Map.Map UUID Int64)
ownerSequences admin = Map.fromList <$> (query_ admin "SELECT owner_id,sync_seq FROM genesis.accounts ORDER BY owner_id" :: IO [(UUID, Int64)])

-- Compare all prior synthetic rows, including 027 data, all account fields
-- except the separately verified sequence increments, and identity state.
retainedHashes :: Connection -> IO [[Only T.Text]]
retainedHashes admin =
  traverse
    (query_ admin)
    [ "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.originals t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000280000' AND '00000000-0000-4000-8000-000000289999'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.session_state t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000280000' AND '00000000-0000-4000-8000-000000289999'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,operation_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.operation_receipts t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000280000' AND '00000000-0000-4000-8000-000000289999'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,seq),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.changes t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000280000' AND '00000000-0000-4000-8000-000000289999'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t)-'sync_seq' ORDER BY owner_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.accounts t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.auth_sessions t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.prod_session_grants t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY credential_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.prod_credentials t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.alpha_session_grants t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,entitlement),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.entitlements t"
    ]

rowCounts :: Connection -> UUID -> UUID -> IO [(Int64, Int64, Int64, Int64)]
rowCounts admin lo hi = query admin "SELECT (SELECT count(*) FROM genesis.originals WHERE session_id BETWEEN ? AND ?),(SELECT count(*) FROM genesis.session_state WHERE session_id BETWEEN ? AND ?),(SELECT count(*) FROM genesis.operation_receipts WHERE session_id BETWEEN ? AND ?),(SELECT count(*) FROM genesis.changes WHERE session_id BETWEEN ? AND ?)" (lo, hi, lo, hi, lo, hi, lo, hi)

-- Independently validate every durable row, including possible acknowledged
-- late or unacknowledged committed write. No speculatively replayed writes.
verifyPhaseWrites :: Connection -> Int -> Int -> Int -> Map.Map UUID Int64 -> [Logical] -> IO (Int, [Int], Int)
verifyPhaseWrites admin arm stage count prior logical = do
  let lo = sessionUUID (sessionId (numberFor arm stage 0))
      hi = sessionUUID (sessionId (numberFor arm stage (count - 1)))
      writes = filter ((== "archive") . logicalOperation) logical
      attempted = filter ((> 0) . logicalSentAttempts) writes
      expected = Map.fromList [(sessionUUID (sessionId (numberFor arm stage (logicalIndex item))), item) | item <- attempted]
      acknowledged = Set.fromList [sessionUUID (sessionId (numberFor arm stage (logicalIndex item))) | item <- attempted, logicalAcknowledged item]
  rows <- query admin "SELECT o.owner_id,o.session_id,r.operation_id,o.original_utf8,encode(o.original_sha256,'hex'),o.archive_seq, r.kind='archive' AND c.kind='archived' AND c.resource_revision=1 AND r.change_seq=o.archive_seq AND c.seq=o.archive_seq AND r.receipt=jsonb_build_object('accountId',r.owner_id::text,'sessionId',r.session_id::text,'operationId',r.operation_id::text,'schemaVersion',1,'textSha256',encode(o.original_sha256,'hex'),'completedAt',to_char(o.completed_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.MS\"Z\"'),'originalRevision','1','changeSequence',r.change_seq::text,'result','archived'), o.completed_at='2026-12-29T13:24:00.000Z'::timestamptz AND o.started_at IS NULL AND s.revision=1 AND s.status='draft' AND s.metadata_version=1 AND s.trashed_at IS NULL AND s.title IS NULL AND cardinality(s.tags)=0 AND s.extensions='{}'::jsonb FROM genesis.originals o JOIN genesis.operation_receipts r USING(owner_id,session_id) JOIN genesis.changes c USING(owner_id,session_id) JOIN genesis.session_state s USING(owner_id,session_id) WHERE o.session_id BETWEEN ? AND ? ORDER BY o.owner_id,o.archive_seq" (lo, hi) :: IO [(UUID, UUID, UUID, B.ByteString, T.Text, Int64, Bool, Bool)]
  let actual = Set.fromList [sid | (_, sid, _, _, _, _, _, _) <- rows]
      durableCount = length rows
  Set.size actual `shouldBe` durableCount
  actual `shouldSatisfy` (`Set.isSubsetOf` Map.keysSet expected)
  acknowledged `shouldSatisfy` (`Set.isSubsetOf` actual)
  let nRows = fromIntegral durableCount
  rowCounts admin lo hi `shouldReturn` [(nRows, nRows, nRows, nRows)]
  forM_ rows $ \(oid, sid, opid, bytes, digest, _, receiptOK, stateOK) -> case Map.lookup sid expected of
    Nothing -> expectationFailure "unattempted paced write was durable"
    Just item -> do
      let index = logicalIndex item
          n = index `mod` 100 + 1
          expectedBody = expectedBytes arm stage index
      oid `shouldBe` accountUUID (ownerId n)
      opid `shouldBe` operationUUID (operationId (numberFor arm stage index))
      bytes `shouldBe` expectedBody
      digest `shouldBe` T.pack (show (hash expectedBody :: Digest SHA256))
      receiptOK `shouldBe` True
      stateOK `shouldBe` True
  let byOwner = Map.fromListWith (<>) [(oid, [seqNo]) | (oid, _, _, _, _, seqNo, _, _) <- reverse rows]
      expectedAfter = Map.mapWithKey (\oid seqNo -> seqNo + fromIntegral (length (Map.findWithDefault [] oid byOwner))) prior
  forM_ (Map.toList byOwner) $ \(oid, seqs) -> case Map.lookup oid prior of
    Nothing -> expectationFailure "unexpected paced owner sequence"
    Just old -> seqs `shouldBe` [old + 1 .. old + fromIntegral (length seqs)]
  ownerSequences admin `shouldReturn` expectedAfter
  let actualIndices = [logicalIndex item | sid <- Set.toList actual, Just item <- [Map.lookup sid expected]]
  length actualIndices `shouldBe` durableCount
  pure (length attempted, actualIndices, Set.size (actual `Set.difference` acknowledged))

measurePaced :: Connection -> RolePools -> ReadinessMonitor -> Arm -> Int -> Int -> FilePath -> IO Int
measurePaced admin pools monitor (Arm arm variant maximumAttempts port admission meter bearer archive) stage rate report = do
  let count = rate * windowSeconds
      lo = sessionUUID (sessionId (numberFor arm stage 0))
      hi = sessionUUID (sessionId (numberFor arm stage (count - 1)))
  rowCounts admin lo hi `shouldReturn` [(0, 0, 0, 0)]
  prior <- ownerSequences admin
  callProcess "python3" ["test/prod-archive-paced.py", show port, "ready"]
  LoadLab.waitFor 5000000 (LoadLab.wireIdle meter)
  modifyMVar_ meter (const (pure LoadLab.emptyWire))
  beforeAdmission <- admission
  oldBearer <- bearer
  oldArchive <- archive
  oldQueue <- bearerWaitStats pools
  oldAge <- bearerWaitAgeStats pools
  activePermits beforeAdmission `shouldBe` 0
  cpuStart <- getCPUTime
  ((_, LoadLab.ResourcePeak samples rss roles work sampledAdmission), readySamples) <-
    withReadinessSamples monitor $
      LoadLab.withResourceSamples pools admission $
        callProcess "python3" ["test/prod-archive-paced.py", show port, "phase", show arm, show stage, show maximumAttempts, report]
  cpuEnd <- getCPUTime
  LoadLab.waitFor 5000000 (LoadLab.wireIdle meter)
  LoadLab.waitFor 5000000 ((== 0) . activePermits <$> admission)
  afterAdmission <- admission
  b <- leaseDelta oldBearer <$> bearer
  a <- leaseDelta oldArchive <$> archive
  q <- queueDelta oldQueue <$> bearerWaitStats pools
  ages <- ageDelta oldAge <$> bearerWaitAgeStats pools
  LoadLab.WireStats arrivals responses idle peakWire <- readMVar meter
  raw <- B.readFile report
  value <- either (const (fail "invalid paced private metrics JSON")) pure (JSON.eitherDecodeStrict' raw)
  (summary, total, perOp, logical, workerPeak, clientPeak) <- either (const (fail "invalid paced private report schema")) pure (parseEither parseReport value)
  verifyLogical maximumAttempts count logical
  verifyTotals logical total
  forM_ perOp $ \(operation, subtotal) -> verifyTotals (filter ((== operation) . logicalOperation) logical) subtotal
  forM_ [successAttempts, unavailableAttempts, transportAttempts, unexpectedAttempts, deadlineBeforeSendAttempts, sentAttemptCount, connectNoSendCount] $ \field -> sum (map (field . snd) perOp) `shouldBe` field total
  workerPeak `shouldSatisfy` (<= 16)
  clientPeak `shouldSatisfy` (<= workerPeak)
  let admitted = totalAdmitted afterAdmission - totalAdmitted beforeAdmission
      refused = totalRefused afterAdmission - totalRefused beforeAdmission
      terminal decisions = sum (take 3 (drop 1 decisions))
      residual = toInteger (unavailableAttempts total) - refused - terminal b - terminal a
  all (>= 0) (b <> a <> q <> ages) `shouldBe` True
  arrivals `shouldSatisfy` (<= sentAttemptCount total)
  responses `shouldSatisfy` (<= arrivals)
  admitted + refused `shouldBe` toInteger arrivals
  case (b, a) of
    (bearerUsed : _, archiveUsed : _) -> do
      if transportAttempts total == connectNoSendCount total then sum b `shouldBe` admitted else sum b `shouldSatisfy` (<= admitted)
      sum a `shouldSatisfy` (<= bearerUsed)
      archiveUsed `shouldSatisfy` (>= toInteger (successAttempts total))
    _ -> fail "invalid paced role counters"
  -- Transport ambiguity can include a server response never received by a
  -- client; do not pretend terminal role metrics map exactly to 503 then.
  if transportAttempts total == connectNoSendCount total
    then do
      arrivals `shouldBe` sentAttemptCount total
      responses `shouldBe` arrivals
      residual `shouldSatisfy` (>= 0)
    else pure ()
  case (q, ages) of
    ([enqueued, granted, _, expired, cancelled, closed, unavailableWait], ageSamples : _ : buckets) -> do
      enqueued `shouldBe` granted + expired + cancelled + closed + unavailableWait
      ageSamples `shouldBe` enqueued
      sum buckets `shouldBe` enqueued
    _ -> fail "invalid paced queue or age counters"
  if variant == "fail_fast" then q <> ages `shouldBe` replicate 16 0 else pure ()
  idle `shouldBe` 0
  peakWire `shouldSatisfy` (<= arrivals)
  peakPermits afterAdmission `shouldSatisfy` (<= 2)
  samples `shouldSatisfy` (>= 2)
  and (zipWith (<=) roles [3, 2, 1]) `shouldBe` True
  and (zipWith (<=) work [2, 1, 0]) `shouldBe` True
  case readySamples of
    [healthy, _, _] -> healthy `shouldSatisfy` (> 0)
    _ -> fail "missing paced readiness observations"
  (attemptedWrites, durableIndices, ambiguous) <- verifyPhaseWrites admin arm stage count prior logical
  let durable = length durableIndices
  B.writeFile report (BL.toStrict (JSON.encode (JSON.object ["durableIndices" JSON..= durableIndices])))
  callProcess "python3" ["test/prod-archive-paced.py", show port, "readback", show arm, show stage, report]
  LoadLab.waitFor 5000000 ((== Ready) . readinessStatus <$> readinessSnapshot monitor)
  callProcess "python3" ["test/prod-archive-paced.py", show port, "ready"]
  let safeSummary = case summary of
        JSON.Object fields -> JSON.Object (KM.filterWithKey (\key _ -> key `elem` ["schemaVersion", "arm", "stage", "plannedRatePerSecond", "plannedWindowMs", "logicalDeadlineMs", "driverLateThresholdMs", "workerLimit", "maximumAttempts", "actualSchedulerDurationMs", "actualDrainDurationMs", "peakDriverWorkers", "peakClientRequests", "actualRatesPerSecond", "total", "perOperation"]) fields)
        _ -> JSON.Null
  LoadLab.emit "GENESIS_HTTP_PACED" $
    JSON.object
      [ "variant" JSON..= variant,
        "retryPolicy" JSON..= (if maximumAttempts == 1 then "none" else "bounded_jitter" :: T.Text),
        "client" JSON..= safeSummary,
        "admitted" JSON..= admitted,
        "admissionRefused" JSON..= refused,
        "waiArrivals" JSON..= arrivals,
        "waiResponseCallbacksCompleted" JSON..= responses,
        "peakWaiInFlight" JSON..= peakWire,
        "bearerLeaseUsedBusyUnavailableClosedException" JSON..= b,
        "archiveLeaseUsedBusyUnavailableClosedException" JSON..= a,
        "bearerQueueEnqueuedGrantedFullExpiredCancelledClosedUnavailable" JSON..= q,
        "bearerQueueAgeSamplesTotalNanosUpTo1_5_10_25_50_100_Over100ms" JSON..= ages,
        "residual503OrTransportOverlap" JSON..= residual,
        "roleAttributionExactWithoutSentTransportError" JSON..= (transportAttempts total == connectNoSendCount total),
        "sampledReadinessReadyUnknownUnavailable" JSON..= readySamples,
        "readinessHttpBeforeAfter" JSON..= ([200, 200] :: [Int]),
        "resourceSampleCount" JSON..= samples,
        "sampledServerPeakRssKiB" JSON..= rss,
        "sampledRolePidPeaksArchiveBearerEntry" JSON..= roles,
        "sampledLeasedWorkPeaksArchiveBearerEntry" JSON..= work,
        "sampledAdmissionPeak" JSON..= sampledAdmission,
        "serverCpuMillisIncludingSamplingAndDriverStartup" JSON..= (fromIntegral (cpuEnd - cpuStart) / 1e9 :: Double),
        "sendAttemptedWrites" JSON..= attemptedWrites,
        "durableWrites" JSON..= durable,
        "independentHttpReadbacks" JSON..= durable,
        "durableUnacknowledged" JSON..= ambiguous,
        "priorAllOwnerSequenceSum" JSON..= sum (Map.elems prior),
        "ghc" JSON..= (Info.compilerName <> " " <> showVersion Info.fullCompilerVersion)
      ]
  pure durable

productionArchivePacedSpec :: Spec
productionArchivePacedSpec = it "measures independently paced mixed HTTP starts, bounded explicit jitter and exact committed/ambiguous write integrity under unchanged caps" $
  withSyntheticAdmin $ \admin -> do
    LoadLab.waitFor 5000000 ((== [0, 0, 0]) <$> LoadLab.roleCounts admin)
    LoadLab.workloadRowCounts admin `shouldReturn` [(192, 192, 192, 192)]
    let lo = sessionUUID (sessionId 280000)
        hi = sessionUUID (sessionId 289999)
    rowCounts admin lo hi `shouldReturn` [(0, 0, 0, 0)]
    prior <- retainedHashes admin
    LoadLab.emitEnvironment admin
    callProcess "python3" ["test/prod-archive-paced.py", "0", "self-test"]
    let key = fromJust (mkArchiveServiceKey "archive-lab" (B.replicate 64 99))
        limits = fromJust (mkArchiveLimits 3700000 3800000)
        cursor = fromJust (mkCursorSecret (B.replicate 32 73))
        policy = fromJust (mkReadinessPolicy 150 1000)
        fifoPolicy = fromJust (mkPoolWaitPolicy 100)
    durableTotal <- withRoleComposition LoadLab.composition $ \pools -> withReadinessMonitor policy pools $ \monitor -> do
      LoadLab.waitFor 5000000 ((== Ready) . readinessStatus <$> readinessSnapshot monitor)
      (fast, fastAdmission, fastBearer, fastArchive) <- productionArchiveApplicationComparison Nothing key limits pools monitor cursor
      (fifo, fifoAdmission, fifoBearer, fifoArchive) <- productionArchiveApplicationComparison (Just fifoPolicy) key limits pools monitor cursor
      fastMeter <- newMVar LoadLab.emptyWire
      fifoMeter <- newMVar LoadLab.emptyWire
      withLoopbackServer (LoadLab.observeWire fastMeter fast) $ \fastPort -> withLoopbackServer (LoadLab.observeWire fifoMeter fifo) $ \fifoPort -> do
        let arms = [Arm 1 "fail_fast" 1 fastPort fastAdmission fastMeter fastBearer fastArchive, Arm 2 "fifo_100ms" 1 fifoPort fifoAdmission fifoMeter fifoBearer fifoArchive, Arm 3 "fail_fast" 3 fastPort fastAdmission fastMeter fastBearer fastArchive, Arm 4 "fifo_100ms" 3 fifoPort fifoAdmission fifoMeter fifoBearer fifoArchive]
        forM_ [fastPort, fifoPort] $ \port -> callProcess "python3" ["test/prod-archive-paced.py", show port, "warmup"]
        total <- newIORef (0 :: Int)
        withObservationFile $ \report -> forM_ (zip [1 ..] rates) $ \(stage, rate) -> do
          -- Alternate first variant and retry-order across stages; state
          -- accumulates, same retained read/sync target, no hidden reset.
          let ordered = if even stage then reverse arms else arms
          forM_ ordered $ \arm -> do
            armNumber arm `shouldSatisfy` (\n -> n >= 1 && n <= 4)
            count <- measurePaced admin pools monitor arm stage rate report
            modifyIORef' total (+ count)
        forM_ [fastPort, fifoPort] $ \port -> callProcess "python3" ["test/prod-archive-load.py", show port, "foreign"]
        readIORef total
    retainedHashes admin `shouldReturn` prior
    let n = fromIntegral durableTotal
    rowCounts admin lo hi `shouldReturn` [(n, n, n, n)]
    LoadLab.workloadRowCounts admin `shouldReturn` [(192, 192, 192, 192)]
    LoadLab.waitFor 5000000 ((== [0, 0, 0]) <$> LoadLab.roleCounts admin)
    LoadLab.emit "GENESIS_HTTP_PACED_INTEGRITY" $ JSON.object ["plannedLogical" JSON..= (2720 :: Int), "durableWrites" JSON..= durableTotal, "retainedSyntheticHashesUnchanged" JSON..= True, "extraRowsOrRoleBackends" JSON..= (0 :: Int)]
