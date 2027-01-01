{-# LANGUAGE OverloadedStrings #-}

-- Real disposable PostgreSQL restricted connections. Capacity 2+reserved
-- is an isolated invariant check, not a production throughput measurement.
module RolePoolSpec (rolePoolSpec) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async
import Control.Concurrent.MVar
import Control.Exception (SomeException, bracketOnError, try)
import Control.Monad (unless, void)
import Core.Error
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.ByteString as B
import Data.IORef
import Data.Maybe (fromJust, isNothing)
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Database.PostgreSQL.Simple
import Infrastructure.DB.RolePool
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (ReadOwnArchive))
import Modules.Identity.Context
import ProductionLabHarness
import System.Timeout (timeout)
import Test.Hspec hiding (context)

appRole, bearerRole :: T.Text
appRole = "mt_context_prod_app"
bearerRole = "mt_context_prod_bearer"

withPool :: Int -> T.Text -> (RolePool -> IO a) -> IO a
withPool capacity role = withRolePool (fromJust (mkPoolCapacity capacity)) "mt_genesis_lab" role (openRole role)

pid :: Connection -> IO Int
pid connection = do
  result <- query_ connection "SELECT pg_backend_pid()" :: IO [Only Int]
  case result of
    [Only actual] -> pure actual
    _ -> fail "missing synthetic backend PID"

rolePids :: Connection -> T.Text -> IO (Set.Set Int)
rolePids admin role = Set.fromList . map fromOnly <$> query admin "SELECT pid FROM pg_stat_activity WHERE datname=current_database() AND usename=? AND backend_type='client backend'" (Only role)

within :: IO a -> IO a
within action = do
  result <- timeout 2000000 action
  maybe (expectationFailure "synthetic synchronization deadline exceeded" >> fail "deadline") pure result

waitFor :: IO Bool -> IO ()
waitFor condition = within loop
  where
    loop = do
      ready <- condition
      unless ready (threadDelay 20000 >> loop)

hold :: RolePool -> MVar Int -> MVar () -> IO (PoolResult ())
hold pool started release = tryPoolUse pool $ \connection -> pid connection >>= putMVar started >> takeMVar release

expectUsed :: RolePool -> (Connection -> IO a) -> IO a
expectUsed pool action = do
  result <- tryPoolUse pool action
  case result of
    PoolUsed a -> pure a
    _ -> expectationFailure "expected isolated pool lease" >> fail "lease absent"

expectInvariant :: PoolInvariant -> IO a -> Expectation
expectInvariant expected action = do
  result <- try (void action) :: IO (Either PoolInvariant ())
  result `shouldBe` Left expected

expectFailure :: IO a -> Expectation
expectFailure action = do
  result <- try (void action) :: IO (Either SomeException ())
  case result of
    Left _ -> pure ()
    Right _ -> expectationFailure "expected failed isolated pool operation"

fixtureToken :: Int -> T.Text
fixtureToken n = T.pack (show (hash (TE.encodeUtf8 ("typed-tenant-020-initial-" <> T.pack (show n))) :: Digest SHA256))

withContexts :: (AccountContext -> AccountContext -> IO a) -> IO a
withContexts action = withRole bearerRole $ \connection -> do
  first <- authenticateProduction connection (fixtureToken 1) >>= expectContext
  second <- authenticateProduction connection (fixtureToken 2) >>= expectContext
  accountId first `shouldNotBe` accountId second
  action first second

readOwner :: Connection -> AccountContext -> IO T.Text
readOwner connection context = withAuthorizedAccount connection context (accountId context) ReadOwnArchive SharedRead $ \active _ _ -> do
  rows <- query_ active "SELECT owner_id::text FROM genesis.accounts" :: IO [Only T.Text]
  case rows of
    [Only found] -> pure found
    _ -> fail "owner scope was not exact"

ownerText :: AccountContext -> T.Text
ownerText context = T.pack (show (accountUUID (accountId context)))

killScoped :: Connection -> T.Text -> Int -> IO ()
killScoped admin role target = do
  observed <- rolePids admin role
  unless (Set.member target observed) (fail "refusing unexpected synthetic backend PID")
  (query admin "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname=current_database() AND usename=? AND pid=? AND backend_type='client backend'" (role, target) :: IO [Only Bool]) `shouldReturn` [Only True]
  waitFor (Set.notMember target <$> rolePids admin role)

rolePoolSpec :: Spec
rolePoolSpec = describe "isolated bounded role pools and independent probes" $ do
  it "counts actual physical role slots, rejects overload immediately, and keeps probe capacity separate" $
    withSyntheticAdmin $ \admin -> do
      isNothing (mkPoolCapacity 0) `shouldBe` True
      isNothing (mkPoolCapacity 9) `shouldBe` True
      withPool 2 appRole $ \app -> withPool 1 bearerRole $ \bearer -> do
        a <- newEmptyMVar
        b <- newEmptyMVar
        endA <- newEmptyMVar
        endB <- newEmptyMVar
        probeStart <- newEmptyMVar
        probeEnd <- newEmptyMVar
        withAsync (hold app a endA) $ \one -> withAsync (hold app b endB) $ \two -> do
          first <- within (takeMVar a)
          second <- within (takeMVar b)
          first `shouldNotBe` second
          called <- newIORef False
          within (tryPoolUse app (\_ -> writeIORef called True)) `shouldReturn` PoolBusy
          readIORef called `shouldReturn` False
          poolState app `shouldReturn` PoolState 0 2 0 False False False
          rolePids admin appRole `shouldReturn` Set.fromList [first, second]
          withAsync (tryPoolProbe app (\connection -> pid connection >>= putMVar probeStart >> takeMVar probeEnd >> pure True)) $ \health -> do
            reserved <- within (takeMVar probeStart)
            reserved `shouldNotBe` first
            reserved `shouldNotBe` second
            rolePids admin appRole `shouldReturn` Set.fromList [first, second, reserved]
            within (tryPoolProbe app (const (pure True))) `shouldReturn` ProbeInFlight
            within (tryPoolUse app (const (pure ()))) `shouldReturn` PoolBusy
            independent <- expectUsed bearer $ \connection -> do
              expectSqlState "42501" (query_ connection "SELECT original_utf8 FROM genesis.originals LIMIT 0" :: IO [Only B.ByteString])
              pid connection
            rolePids admin bearerRole `shouldReturn` Set.singleton independent
            putMVar probeEnd ()
            within (wait health) `shouldReturn` ProbeHealthy
          tryPoolProbe app (const (pure True)) `shouldReturn` ProbeHealthy
          rolePids admin appRole >>= (\actual -> Set.size actual `shouldBe` 3)
          putMVar endA ()
          putMVar endB ()
          within (wait one) `shouldReturn` PoolUsed ()
          within (wait two) `shouldReturn` PoolUsed ()
          poolState app `shouldReturn` PoolState 2 0 0 False False False
      waitFor ((&&) <$> (Set.null <$> rolePids admin appRole) <*> (Set.null <$> rolePids admin bearerRole))

  it "rejects dirty role/transaction/GUC/policy, resets other settings, and reuses only clean owner transactions" $
    withSyntheticAdmin $ \admin -> withContexts $ \first second -> withPool 1 appRole $ \app -> do
      initial <- expectUsed app $ \connection -> do
        readOwner connection first `shouldReturn` ownerText first
        expectSqlState "42501" (execute_ connection "SET ROLE genesis_prod_context_api")
        expectSqlState "42501" (execute_ connection "SET SESSION AUTHORIZATION mt_context_prod_bearer")
        gucCleared connection
        pid connection
      expectUsed
        app
        ( \connection -> do
            asResult (withAuthorizedAccount connection first (accountId first) ReadOwnArchive SharedRead (\_ _ _ -> reject WrongAccount :: IO ())) `shouldReturn` Left WrongAccount
            readOwner connection second `shouldReturn` ownerText second
            gucCleared connection
            void (execute_ connection "SET application_name='synthetic-pool-reset'")
        )
      expectUsed
        app
        ( \connection -> do
            (query_ connection "SELECT current_setting('application_name')" :: IO [Only T.Text]) `shouldReturn` [Only ""]
            pid connection
        )
        `shouldReturn` initial
      expectInvariant UnexpectedConnectionIdentity $ tryPoolUse app $ \connection -> void (query connection "SELECT set_config('app.owner_id',?,false)" (Only (ownerText first)) :: IO [Only T.Text])
      waitFor (Set.notMember initial <$> rolePids admin appRole)
      afterGuc <- expectUsed app $ \connection -> (readOwner connection second `shouldReturn` ownerText second) >> pid connection
      afterGuc `shouldNotBe` initial
      expectInvariant ConnectionNotIdle $ tryPoolUse app (\connection -> void (execute_ connection "BEGIN"))
      waitFor (Set.notMember afterGuc <$> rolePids admin appRole)
      afterTransaction <- expectUsed app pid
      expectInvariant ConnectionPolicyChanged $ tryPoolUse app (\connection -> void (execute_ connection "SET statement_timeout='5s'"))
      waitFor (Set.notMember afterTransaction <$> rolePids admin appRole)
      expectUsed app (\connection -> readOwner connection first) `shouldReturn` ownerText first
      called <- newIORef False
      withRolePool (fromJust (mkPoolCapacity 1)) "mt_genesis_lab" appRole (openRole bearerRole) $ \wrong ->
        expectInvariant UnexpectedConnectionIdentity (tryPoolUse wrong (\_ -> writeIORef called True))
      readIORef called `shouldReturn` False

  it "discards cancelled and failed work, proves actual DB timeout/termination and later reconnect without replay" $
    withSyntheticAdmin $ \admin -> withContexts $ \first second -> withPool 1 appRole $ \app -> do
      entered <- newEmptyMVar
      release <- newEmptyMVar
      calls <- newIORef (0 :: Int)
      withAsync
        ( tryPoolUse
            app
            ( \connection -> do
                modifyIORef' calls (+ 1)
                withAuthorizedAccount connection first (accountId first) ReadOwnArchive SharedRead $ \active _ _ -> pid active >>= putMVar entered >> takeMVar release
            )
        )
        $ \worker -> do
          cancelled <- within (takeMVar entered)
          within (cancel worker)
          outcome <- waitCatch worker
          case outcome of
            Left _ -> pure ()
            Right _ -> expectationFailure "cancelled worker returned success"
          waitFor (Set.notMember cancelled <$> rolePids admin appRole)
      readIORef calls `shouldReturn` 1
      current <- expectUsed app $ \connection -> (readOwner connection second `shouldReturn` ownerText second) >> pid connection
      killScoped admin appRole current
      blockedCalls <- newIORef (0 :: Int)
      expectFailure (tryPoolUse app (\_ -> modifyIORef' blockedCalls (+ 1)))
      readIORef blockedCalls `shouldReturn` 0
      fresh <- expectUsed app pid
      fresh `shouldNotBe` current
      expectSqlState "57014" (tryPoolUse app (\connection -> query_ connection "SELECT true FROM pg_sleep(10)" :: IO [Only Bool]))
      waitFor (Set.notMember fresh <$> rolePids admin appRole)
      held <- newEmptyMVar
      unlock <- newEmptyMVar
      withAsync
        ( withTransaction admin $ do
            void (query admin "SELECT owner_id::text FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only (accountUUID (accountId first))) :: IO [Only T.Text])
            putMVar held ()
            takeMVar unlock
        )
        $ \locker -> do
          within (takeMVar held)
          expectSqlState "55P03" (tryPoolUse app (\connection -> readOwner connection first))
          putMVar unlock ()
          within (wait locker)
      expectUsed app (\connection -> readOwner connection second) `shouldReturn` ownerText second
      reservedPid <- newEmptyMVar
      tryPoolProbe app (\connection -> pid connection >>= putMVar reservedPid >> pure True) `shouldReturn` ProbeHealthy
      reserved <- takeMVar reservedPid
      killScoped admin appRole reserved
      tryPoolProbe app (const (pure True)) `shouldReturn` ProbeUnhealthy
      tryPoolProbe app (const (pure True)) `shouldReturn` ProbeHealthy
      tryPoolProbe app (const (pure False)) `shouldReturn` ProbeUnhealthy
      expectUsed app (\connection -> readOwner connection second) `shouldReturn` ownerText second

  it "recovers connector failure and pre-return cancellation without leaking a physical slot or replaying work" $
    withSyntheticAdmin $ \admin -> do
      attempts <- newIORef (0 :: Int)
      callbackCalls <- newIORef (0 :: Int)
      connecting <- newEmptyMVar
      finishSetup <- newEmptyMVar :: IO (MVar ())
      let connector = do
            attempt <- atomicModifyIORef' attempts (\n -> let next = n + 1 in (next, next))
            case attempt of
              1 -> ioError (userError "synthetic connector failure before opening")
              2 -> bracketOnError (openRole appRole) close $ \connection -> do
                pid connection >>= putMVar connecting
                takeMVar finishSetup
                pure connection
              _ -> openRole appRole
          callback _ = modifyIORef' callbackCalls (+ 1)
      withRolePool (fromJust (mkPoolCapacity 1)) "mt_genesis_lab" appRole connector $ \pool -> do
        expectFailure (tryPoolUse pool callback)
        poolState pool `shouldReturn` PoolState 1 0 0 False False False
        withAsync (tryPoolUse pool callback) $ \worker -> do
          opening <- within (takeMVar connecting)
          rolePids admin appRole `shouldReturn` Set.singleton opening
          poolState pool `shouldReturn` PoolState 0 1 0 False False False
          within (tryPoolUse pool callback) `shouldReturn` PoolBusy
          within (cancel worker)
          waitFor (Set.notMember opening <$> rolePids admin appRole)
        readIORef callbackCalls `shouldReturn` 0
        poolState pool `shouldReturn` PoolState 1 0 0 False False False
        tryPoolUse pool callback `shouldReturn` PoolUsed ()
        readIORef attempts `shouldReturn` 3
        readIORef callbackCalls `shouldReturn` 1
      waitFor (Set.null <$> rolePids admin appRole)

  it "closes admission before draining, and a cancelled scope never recaches a returning connection" $
    withSyntheticAdmin $ \admin -> do
      published <- newEmptyMVar
      finishScope <- newEmptyMVar
      entered <- newEmptyMVar
      finishWorker <- newEmptyMVar
      withAsync (withPool 1 appRole $ \pool -> putMVar published pool >> takeMVar finishScope) $ \scope -> do
        pool <- within (takeMVar published)
        withAsync (hold pool entered finishWorker) $ \worker -> do
          active <- within (takeMVar entered)
          tryPoolProbe pool (const (pure True)) `shouldReturn` ProbeHealthy
          putMVar finishScope ()
          waitFor (admissionClosed <$> poolState pool)
          tryPoolUse pool (const (pure ())) `shouldReturn` PoolClosed
          tryPoolProbe pool (const (pure True)) `shouldReturn` ProbeClosed
          waitFor ((== Set.singleton active) <$> rolePids admin appRole)
          within (cancel scope)
          putMVar finishWorker ()
          within (wait worker) `shouldReturn` PoolUsed ()
          waitFor (Set.null <$> rolePids admin appRole)

  it "admits one FIFO waiter, denies a third callback, preserves reserved probes and never lets fail-fast steal its turn" $
    withSyntheticAdmin $ \admin -> do
      isNothing (mkPoolWaitPolicy 0) `shouldBe` True
      isNothing (mkPoolWaitPolicy 5001) `shouldBe` True
      let policy = fromJust (mkPoolWaitPolicy 4000)
      withPool 1 bearerRole $ \pool -> do
        first <- newEmptyMVar
        releaseFirst <- newEmptyMVar
        queued <- newEmptyMVar
        releaseQueued <- newEmptyMVar
        stolen <- newIORef (0 :: Int)
        withAsync (hold pool first releaseFirst) $ \active -> do
          activePid <- within (takeMVar first)
          withAsync (tryPoolUseWaiting policy pool (\connection -> pid connection >>= putMVar queued >> takeMVar releaseQueued)) $ \waiter -> do
            waitFor ((== 1) <$> waitingWork pool)
            within (tryPoolUseWaiting policy pool (\_ -> modifyIORef' stolen (+ 1))) `shouldReturn` PoolBusy
            within (tryPoolUse pool (\_ -> modifyIORef' stolen (+ 1))) `shouldReturn` PoolBusy
            tryPoolProbe pool (const (pure True)) `shouldReturn` ProbeHealthy
            rolePids admin bearerRole >>= (\actual -> Set.size actual `shouldBe` 2)
            putMVar releaseFirst ()
            -- Race repeated fail-fast checkouts against the returning lease.
            -- The queued caller deliberately holds its turn once admitted.
            let challenge = do
                  done <- not <$> isEmptyMVar queued
                  unless done $ do
                    tryPoolUse pool (\_ -> modifyIORef' stolen (+ 1)) `shouldReturn` PoolBusy
                    threadDelay 1000
                    challenge
            within challenge
            within (takeMVar queued) `shouldReturn` activePid
            within (wait active) `shouldReturn` PoolUsed ()
            waitingWork pool `shouldReturn` 0
            readIORef stolen `shouldReturn` 0
            putMVar releaseQueued ()
            within (wait waiter) `shouldReturn` PoolUsed ()
            poolWaitStats pool `shouldReturn` PoolWaitStats 1 1 1 0 0 0 0
            verifyAgeSamples pool 1
      waitFor (Set.null <$> rolePids admin bearerRole)

  it "removes expired/cancelled FIFO tickets, never runs their callbacks, and admits a later waiter" $
    withSyntheticAdmin $ \admin -> withPool 1 bearerRole $ \pool -> do
      first <- newEmptyMVar
      releaseFirst <- newEmptyMVar
      called <- newIORef (0 :: Int)
      let long = fromJust (mkPoolWaitPolicy 4000)
          short = fromJust (mkPoolWaitPolicy 100)
          callback _ = modifyIORef' called (+ 1)
      withAsync (hold pool first releaseFirst) $ \active -> do
        _ <- within (takeMVar first)
        withAsync (tryPoolUseWaiting long pool callback) $ \cancelled -> do
          waitFor ((== 1) <$> waitingWork pool)
          within (cancel cancelled)
        waitingWork pool `shouldReturn` 0
        within (tryPoolUseWaiting short pool callback) `shouldReturn` PoolBusy
        waitingWork pool `shouldReturn` 0
        readIORef called `shouldReturn` 0
        withAsync (tryPoolUseWaiting long pool callback) $ \later -> do
          waitFor ((== 1) <$> waitingWork pool)
          putMVar releaseFirst ()
          within (wait active) `shouldReturn` PoolUsed ()
          within (wait later) `shouldReturn` PoolUsed ()
        waitingWork pool `shouldReturn` 0
        readIORef called `shouldReturn` 1
        poolWaitStats pool `shouldReturn` PoolWaitStats 3 1 0 1 1 0 0
        verifyAgeSamples pool 3
        age <- poolWaitAgeStats pool
        waitAgeTotalNanos age `shouldSatisfy` (>= 100000000)
        rolePids admin bearerRole >>= (\actual -> Set.size actual `shouldBe` 1)

  it "closes a waiting FIFO immediately without consuming work or reserved probe capacity" $
    withSyntheticAdmin $ \admin -> do
      published <- newEmptyMVar
      finishScope <- newEmptyMVar
      entered <- newEmptyMVar
      finishWorker <- newEmptyMVar
      called <- newIORef False
      let policy = fromJust (mkPoolWaitPolicy 4000)
      withAsync (withPool 1 bearerRole $ \pool -> putMVar published pool >> takeMVar finishScope) $ \scope -> do
        pool <- within (takeMVar published)
        withAsync (hold pool entered finishWorker) $ \worker -> do
          activePid <- within (takeMVar entered)
          withAsync (tryPoolUseWaiting policy pool (\_ -> writeIORef called True)) $ \waiter -> do
            waitFor ((== 1) <$> waitingWork pool)
            tryPoolProbe pool (const (pure True)) `shouldReturn` ProbeHealthy
            putMVar finishScope ()
            waitFor (admissionClosed <$> poolState pool)
            within (wait waiter) `shouldReturn` PoolClosed
            waitingWork pool `shouldReturn` 0
            readIORef called `shouldReturn` False
            poolWaitStats pool `shouldReturn` PoolWaitStats 1 0 0 0 0 1 0
            verifyAgeSamples pool 1
            tryPoolUseWaiting policy pool (const (pure ())) `shouldReturn` PoolClosed
            tryPoolProbe pool (const (pure True)) `shouldReturn` ProbeClosed
            waitFor ((== Set.singleton activePid) <$> rolePids admin bearerRole)
            putMVar finishWorker ()
            within (wait worker) `shouldReturn` PoolUsed ()
          within (wait scope)
        waitFor (Set.null <$> rolePids admin bearerRole)

verifyAgeSamples :: RolePool -> Integer -> Expectation
verifyAgeSamples pool expected = do
  age <- poolWaitAgeStats pool
  waitAgeSamples age `shouldBe` expected
  sum [waitAgeUpTo1ms age, waitAgeUpTo5ms age, waitAgeUpTo10ms age, waitAgeUpTo25ms age, waitAgeUpTo50ms age, waitAgeUpTo100ms age, waitAgeOver100ms age] `shouldBe` expected
  waitAgeTotalNanos age `shouldSatisfy` (> 0)
