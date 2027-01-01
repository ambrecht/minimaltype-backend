{-# LANGUAGE OverloadedStrings #-}

-- Only guarded disposable PostgreSQL restricted roles and actual local
-- monotonic observations; no production readiness/throughput thresholds.
module RoleReadinessSpec (roleReadinessSpec, scopeProbe) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async
import Control.Concurrent.MVar
import Control.Exception (SomeException, bracket_, throwIO, try)
import Control.Monad (forM_, replicateM_, unless, void)
import Data.IORef
import Data.Maybe (fromJust, isNothing)
import qualified Data.Set as Set
import qualified Data.Text as T
import Database.PostgreSQL.Simple
import Infrastructure.DB.ConnectionUse
import Infrastructure.DB.RoleComposition
import Infrastructure.DB.RolePool (PoolResult (..), PoolState (probeLeased))
import ProductionLabHarness
import System.Timeout (timeout)
import Test.Hspec hiding (pending)

roleName :: RoleLane -> T.Text
roleName ArchiveLane = "mt_context_prod_app"
roleName BearerLane = "mt_context_prod_bearer"
roleName EntryLane = "mt_context_prod_entry"

lanes :: [RoleLane]
lanes = [ArchiveLane, BearerLane, EntryLane]

backendPid :: Connection -> IO Int
backendPid connection = do
  rows <- query_ connection "SELECT pg_backend_pid()" :: IO [Only Int]
  case rows of
    [Only actual] -> pure actual
    _ -> fail "missing disposable backend PID"

rolePids :: Connection -> RoleLane -> IO (Set.Set Int)
rolePids admin lane = Set.fromList . map fromOnly <$> query admin "SELECT pid FROM pg_stat_activity WHERE datname=current_database() AND usename=? AND backend_type='client backend'" (Only (roleName lane))

within :: IO a -> IO a
within action = do
  result <- timeout 5000000 action
  maybe (expectationFailure "synthetic readiness synchronization deadline exceeded" >> fail "deadline") pure result

waitFor :: IO Bool -> IO ()
waitFor condition = within loop
  where
    loop = do
      ready <- condition
      unless ready (threadDelay 10000 >> loop)

waitReady :: ReadinessMonitor -> ReadinessStatus -> IO ()
waitReady monitor wanted = waitFor ((== wanted) . readinessStatus <$> readinessSnapshot monitor)

scopeProbe :: RoleLane -> Connection -> IO Bool
scopeProbe lane connection = do
  actual <- query_ connection "SELECT has_function_privilege(current_user,'genesis.prod_context_token_valid(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_authenticate_session(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_issue_authentication_challenge(bytea,bytea,integer)','EXECUTE')" :: IO [(Bool, Bool, Bool)]
  let expected = case lane of
        ArchiveLane -> (True, False, False)
        BearerLane -> (False, True, False)
        EntryLane -> (False, False, True)
  pure (actual == [expected])

plan :: RoleLane -> Int -> (Connection -> IO Bool) -> RolePlan
plan lane capacity = fromJust . mkRolePlan (roleName lane) capacity (openRole (roleName lane))

composition :: RolePlan -> RolePlan -> RolePlan -> PoolComposition
composition archive bearer entry = fromJust (mkPoolComposition 12 3 "mt_genesis_lab" archive bearer entry)

policy :: ReadinessPolicy
policy = fromJust (mkReadinessPolicy 150 700)

holdWork :: RolePools -> RoleLane -> MVar Int -> MVar () -> IO (PoolResult ())
holdWork pools lane started release = tryLaneWork pools lane $ \connection -> do
  scopeProbe lane connection `shouldReturn` True
  backendPid connection >>= putMVar started
  takeMVar release

data Blocker = Blocker (MVar ()) (MVar ())

newBlocker :: IO Blocker
newBlocker = Blocker <$> newEmptyMVar <*> newEmptyMVar

holdNextProbe :: IORef (Maybe Blocker) -> IO ()
holdNextProbe pending = do
  block <- atomicModifyIORef' pending (\value -> (Nothing, value))
  case block of
    Nothing -> pure ()
    Just (Blocker started release) -> putMVar started () >> takeMVar release

waitBlocker :: Blocker -> IO ()
waitBlocker (Blocker started _) = within (takeMVar started)

releaseBlocker :: Blocker -> IO ()
releaseBlocker (Blocker _ release) = putMVar release ()

noWork :: RolePools -> RoleLane -> Expectation
noWork pools lane = within (tryLaneWork pools lane (const (expectationFailure "saturated callback must not execute"))) `shouldReturn` PoolBusy

allRolePidsGone :: Connection -> IO Bool
allRolePidsGone admin = and <$> mapM (fmap Set.null . rolePids admin) lanes

roleReadinessSpec :: Spec
roleReadinessSpec = describe "isolated role composition and supervised monotonic readiness" $ do
  it "validates distinct exact role plans and total handles plus operations reserve before any connector opens" $ do
    attempted <- newIORef (0 :: Int)
    let connector = modifyIORef' attempted (+ 1) >> fail "fixture connector must not run"
        one lane count = fromJust (mkRolePlan (roleName lane) count connector (const (pure True)))
        a = one ArchiveLane 2
        b = one BearerLane 1
        e = one EntryLane 1
        build limit reserve = mkPoolComposition limit reserve "mt_genesis_lab" a b e
    isNothing (mkRolePlan "" 1 connector (const (pure True))) `shouldBe` True
    isNothing (mkRolePlan (T.replicate 32 "ä") 1 connector (const (pure True))) `shouldBe` True
    isNothing (mkRolePlan "role\0suffix" 1 connector (const (pure True))) `shouldBe` True
    isNothing (mkRolePlan "invalid-cap" 0 connector (const (pure True))) `shouldBe` True
    isNothing (mkRolePlan "invalid-cap" 9 connector (const (pure True))) `shouldBe` True
    isNothing (mkPoolComposition 12 3 "mt_genesis_lab" a a e) `shouldBe` True
    isNothing (mkPoolComposition 12 3 "" a b e) `shouldBe` True
    isNothing (mkPoolComposition 12 3 (T.replicate 32 "ä") a b e) `shouldBe` True
    isNothing (mkPoolComposition 12 3 "database\0suffix" a b e) `shouldBe` True
    isNothing (build 9 3) `shouldBe` True
    isNothing (build 12 0) `shouldBe` True
    isNothing (build maxBound maxBound) `shouldBe` True
    compositionBudget (fromJust (build 12 3)) `shouldBe` PoolBudget 12 4 3 3
    compositionBudget (fromJust (build 10 3)) `shouldBe` PoolBudget 10 4 3 3
    isNothing (mkReadinessPolicy 99 700) `shouldBe` True
    isNothing (mkReadinessPolicy 150 299) `shouldBe` True
    isNothing (mkReadinessPolicy 150 60001) `shouldBe` True
    isNothing (mkReadinessPolicy maxBound maxBound) `shouldBe` True
    readIORef attempted `shouldReturn` 0

  it "keeps all three reserved probes fresh under saturation, reports actual failed reconnect, restores without replay" $
    withSyntheticAdmin $ \admin -> do
      waitFor (allRolePidsGone admin)
      archiveObserved <- newIORef Nothing
      failedOpen <- newIORef (0 :: Int)
      blockEntry <- newIORef Nothing
      let archiveConnector = do
            result <- try (openRole (roleName ArchiveLane)) :: IO (Either SomeException Connection)
            case result of
              Left failure -> modifyIORef' failedOpen (+ 1) >> throwIO failure
              Right connection -> pure connection
          archiveProbe connection = do
            current <- backendPid connection
            writeIORef archiveObserved (Just current)
            scopeProbe ArchiveLane connection
          archive = fromJust (mkRolePlan (roleName ArchiveLane) 2 archiveConnector archiveProbe)
          bearer = plan BearerLane 1 (scopeProbe BearerLane)
          entry = plan EntryLane 1 (\connection -> scopeProbe EntryLane connection <* holdNextProbe blockEntry)
      withRoleComposition (composition archive bearer entry) $ \pools -> do
        a1 <- newEmptyMVar
        a2 <- newEmptyMVar
        b1 <- newEmptyMVar
        e1 <- newEmptyMVar
        releaseA1 <- newEmptyMVar
        releaseA2 <- newEmptyMVar
        releaseB <- newEmptyMVar
        releaseE <- newEmptyMVar
        withAsync (holdWork pools ArchiveLane a1 releaseA1) $ \workerA1 ->
          withAsync (holdWork pools ArchiveLane a2 releaseA2) $ \workerA2 ->
            withAsync (holdWork pools BearerLane b1 releaseB) $ \workerB ->
              withAsync (holdWork pools EntryLane e1 releaseE) $ \workerE -> do
                app1 <- within (takeMVar a1)
                app2 <- within (takeMVar a2)
                bearerWorker <- within (takeMVar b1)
                entryWorker <- within (takeMVar e1)
                app1 `shouldNotBe` app2
                forM_ lanes (noWork pools)
                withReadinessMonitor policy pools $ \monitor -> do
                  waitReady monitor Ready
                  readIORef failedOpen `shouldReturn` 0
                  initialProbe <- readIORef archiveObserved >>= maybe (fail "missing actual archive readiness PID") pure
                  rolePids admin ArchiveLane `shouldReturn` Set.fromList [app1, app2, initialProbe]
                  bearerPids <- rolePids admin BearerLane
                  entryPids <- rolePids admin EntryLane
                  Set.size bearerPids `shouldBe` 2
                  Set.member bearerWorker bearerPids `shouldBe` True
                  Set.size entryPids `shouldBe` 2
                  Set.member entryWorker entryPids `shouldBe` True
                  forM_ lanes (noWork pools)
                  -- Pause serial supervisor in the last lane after archive
                  -- probe completion, making its exact reserved PID idle.
                  block <- newBlocker
                  writeIORef blockEntry (Just block)
                  waitBlocker block
                  (query_ admin "SELECT rolcanlogin FROM pg_roles WHERE rolname='mt_context_prod_app'" :: IO [Only Bool]) `shouldReturn` [Only True]
                  bracket_
                    (void (execute_ admin "ALTER ROLE mt_context_prod_app NOLOGIN"))
                    (void (execute_ admin "ALTER ROLE mt_context_prod_app LOGIN"))
                    $ do
                      rolePids admin ArchiveLane `shouldReturn` Set.fromList [app1, app2, initialProbe]
                      (query admin "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname=current_database() AND usename='mt_context_prod_app' AND pid=? AND backend_type='client backend'" (Only initialProbe) :: IO [Only Bool]) `shouldReturn` [Only True]
                      waitFor (Set.notMember initialProbe <$> rolePids admin ArchiveLane)
                      releaseBlocker block
                      waitReady monitor NotReadyUnavailable
                      waitFor ((> 0) <$> readIORef failedOpen)
                      rolePids admin ArchiveLane `shouldReturn` Set.fromList [app1, app2]
                      (query_ admin "SELECT rolcanlogin FROM pg_roles WHERE rolname='mt_context_prod_app'" :: IO [Only Bool]) `shouldReturn` [Only False]
                      waitFor ((== [FreshUnhealthy, FreshHealthy, FreshHealthy]) . map laneHealth . laneReadiness <$> readinessSnapshot monitor)
                      forM_ lanes (noWork pools)
                  waitReady monitor Ready
                  restoredProbe <- readIORef archiveObserved >>= maybe (fail "missing restored archive readiness PID") pure
                  restoredProbe `shouldNotBe` initialProbe
                  rolePids admin ArchiveLane `shouldReturn` Set.fromList [app1, app2, restoredProbe]
                  rolePids admin BearerLane `shouldReturn` bearerPids
                  rolePids admin EntryLane `shouldReturn` entryPids
                  (query_ admin "SELECT rolcanlogin FROM pg_roles WHERE rolname='mt_context_prod_app'" :: IO [Only Bool]) `shouldReturn` [Only True]
                putMVar releaseA1 ()
                putMVar releaseA2 ()
                putMVar releaseB ()
                putMVar releaseE ()
                forM_ [workerA1, workerA2, workerB, workerE] (\worker -> within (wait worker) `shouldReturn` PoolUsed ())
      waitFor (allRolePidsGone admin)

  it "observes no health until completion, ages blocked observations into unknown, and joins a single worker without snapshot fanout" $
    withSyntheticAdmin $ \admin -> do
      waitFor (allRolePidsGone admin)
      initialBlock <- newBlocker
      pending <- newIORef (Just initialBlock)
      archiveCalls <- newIORef (0 :: Int)
      bearerCalls <- newIORef (0 :: Int)
      entryCalls <- newIORef (0 :: Int)
      let observed lane calls connection = modifyIORef' calls (+ 1) >> scopeProbe lane connection
          archive = plan ArchiveLane 2 (\connection -> observed ArchiveLane archiveCalls connection <* holdNextProbe pending)
          bearer = plan BearerLane 1 (observed BearerLane bearerCalls)
          entry = plan EntryLane 1 (observed EntryLane entryCalls)
          counts = mapM readIORef [archiveCalls, bearerCalls, entryCalls]
          pids = mapM (rolePids admin) lanes
      withRoleComposition (composition archive bearer entry) $ \pools -> do
        stoppedMonitor <- withReadinessMonitor policy pools $ \monitor -> do
          waitBlocker initialBlock
          readinessSnapshot monitor `shouldReturn` ReadinessSnapshot NotReadyUnknown (map (\lane -> LaneReadiness lane UnknownHealth Nothing) lanes)
          duplicateCalled <- newIORef False
          duplicate <- try (withReadinessMonitor policy pools (\_ -> writeIORef duplicateCalled True)) :: IO (Either ReadinessMonitorFailure ())
          duplicate `shouldBe` Left ReadinessAlreadyRunning
          readIORef duplicateCalled `shouldReturn` False
          counts `shouldReturn` [1, 0, 0]
          replicateM_ 100 (void (readinessSnapshot monitor))
          counts `shouldReturn` [1, 0, 0]
          releaseBlocker initialBlock
          waitReady monitor Ready
          slow <- newBlocker
          writeIORef pending (Just slow)
          waitBlocker slow
          observedCalls <- counts
          observedPids <- pids
          waitFor ((== replicate 3 UnknownHealth) . map laneHealth . laneReadiness <$> readinessSnapshot monitor)
          stale <- readinessSnapshot monitor
          map laneHealth (laneReadiness stale) `shouldBe` replicate 3 UnknownHealth
          forM_ (laneReadiness stale) (\lane -> maybe (expectationFailure "missing earlier completed observation") (`shouldSatisfy` (>= 700)) (observationAgeMillis lane))
          replicateM_ 100 (void (readinessSnapshot monitor))
          counts `shouldReturn` observedCalls
          pids `shouldReturn` observedPids
          releaseBlocker slow
          waitReady monitor Ready
          -- A subsequent real reserved callback remains blocked when the
          -- scoped supervisor exits; cancellation must join and dispose it.
          stopBlock <- newBlocker
          writeIORef pending (Just stopBlock)
          waitBlocker stopBlock
          state <- lanePoolState pools ArchiveLane
          probeLeased state `shouldBe` True
          pure monitor
        readinessSnapshot stoppedMonitor `shouldReturn` ReadinessSnapshot NotReadyUnknown (map (\lane -> LaneReadiness lane UnknownHealth Nothing) lanes)
        waitFor (Set.null <$> rolePids admin ArchiveLane)
        forM_ lanes (\lane -> lanePoolState pools lane >>= (\state -> probeLeased state `shouldBe` False))
        -- After join the single supervisor reservation can be acquired again
        -- with fresh state, not inherited observations.
        withReadinessMonitor policy pools (\monitor -> waitReady monitor Ready)
      waitFor (allRolePidsGone admin)

  it "prefers a completed fresh availability failure to missing observations, but expires it to unknown" $
    withSyntheticAdmin $ \admin -> do
      actualFailure <- newIORef True
      blocked <- newBlocker
      pending <- newIORef (Just blocked)
      let archive =
            plan
              ArchiveLane
              2
              ( \connection -> do
                  scoped <- scopeProbe ArchiveLane connection
                  denied <- readIORef actualFailure
                  pure (scoped && not denied)
              )
          bearer = plan BearerLane 1 (\connection -> scopeProbe BearerLane connection <* holdNextProbe pending)
          entry = plan EntryLane 1 (scopeProbe EntryLane)
      withRoleComposition (composition archive bearer entry) $ \pools -> withReadinessMonitor policy pools $ \monitor -> do
        waitBlocker blocked
        snapshot <- readinessSnapshot monitor
        readinessStatus snapshot `shouldBe` NotReadyUnavailable
        map laneHealth (laneReadiness snapshot) `shouldBe` [FreshUnhealthy, UnknownHealth, UnknownHealth]
        waitReady monitor NotReadyUnknown
        stale <- readinessSnapshot monitor
        map laneHealth (laneReadiness stale) `shouldBe` replicate 3 UnknownHealth
        case laneReadiness stale of
          LaneReadiness ArchiveLane UnknownHealth (Just age) : _ -> age `shouldSatisfy` (>= 700)
          _ -> expectationFailure "missing last completed failure observation"
        writeIORef actualFailure False
        releaseBlocker blocked
        waitReady monitor Ready
      waitFor (allRolePidsGone admin)

  it "links an unexpected worker exception to its scope and closes all role pools" $
    withSyntheticAdmin $ \admin -> do
      let archive = plan ArchiveLane 2 (\_ -> error "synthetic readiness worker failure")
          bearer = plan BearerLane 1 (scopeProbe BearerLane)
          entry = plan EntryLane 1 (scopeProbe EntryLane)
      blocker <- newEmptyMVar :: IO (MVar ())
      result <- within (try (withRoleComposition (composition archive bearer entry) (\pools -> withReadinessMonitor policy pools (\_ -> takeMVar blocker))) :: IO (Either ExceptionInLinkedThread ()))
      case result of
        Left _ -> pure ()
        Right _ -> expectationFailure "unexpected worker failure was not linked"
      waitFor (allRolePidsGone admin)

  it "counts exact isolated lease outcomes and rethrows failures without fallback or replay" $
    withSyntheticAdmin $ \admin -> do
      let a = plan ArchiveLane 1 (scopeProbe ArchiveLane)
          b = plan BearerLane 1 (scopeProbe BearerLane)
          e = plan EntryLane 1 (scopeProbe EntryLane)
      escaped <- withRoleComposition (composition a b e) $ \pools -> do
        (observed, snapshot) <- observeConnectionUse (laneConnectionUse pools BearerLane)
        called <- newIORef (0 :: Int)
        entered <- newEmptyMVar
        release <- newEmptyMVar
        withAsync (holdWork pools BearerLane entered release) $ \holder -> do
          _ <- within (takeMVar entered)
          tryConnectionUse observed (\_ -> modifyIORef' called (+ 1)) `shouldReturn` PoolBusy
          readIORef called `shouldReturn` 0
          putMVar release ()
          within (wait holder) `shouldReturn` PoolUsed ()
        (try (tryConnectionUse observed (\_ -> modifyIORef' called (+ 1) >> ioError (userError "isolated expected callback failure"))) :: IO (Either IOError (PoolResult ()))) >>= \result -> case result of
          Left _ -> pure ()
          Right _ -> expectationFailure "lease exception was not rethrown"
        readIORef called `shouldReturn` 1
        tryConnectionUse observed (\_ -> modifyIORef' called (+ 1)) `shouldReturn` PoolUsed ()
        snapshot `shouldReturn` LeaseStats 1 1 0 0 1
        pure (observed, snapshot, called)
      let (observed, snapshot, called) = escaped
      tryConnectionUse observed (\_ -> modifyIORef' called (+ 1)) `shouldReturn` PoolClosed
      readIORef called `shouldReturn` 2
      snapshot `shouldReturn` LeaseStats 1 1 0 1 1
      let wrong = fromJust (mkRolePlan (roleName ArchiveLane) 1 (openRole (roleName BearerLane)) (scopeProbe ArchiveLane))
      withRoleComposition (composition wrong b e) $ \pools -> do
        (unavailable, snapshotWrong) <- observeConnectionUse (laneConnectionUse pools ArchiveLane)
        tryConnectionUse unavailable (\_ -> expectationFailure "wrong role callback executed") `shouldReturn` PoolUnavailable
        snapshotWrong `shouldReturn` LeaseStats 0 0 1 0 0
      waitFor (allRolePidsGone admin)
