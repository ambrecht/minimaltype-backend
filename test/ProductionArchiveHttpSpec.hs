{-# LANGUAGE OverloadedStrings #-}

-- Real loopback WAI and marked disposable production-role PostgreSQL. No
-- production account, deployed runtime, external network or real text.
module ProductionArchiveHttpSpec (productionArchiveHttpSpec) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (wait, withAsync)
import Control.Concurrent.MVar
import Control.Exception (bracket_)
import Control.Monad (forM_, unless, void)
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.ByteString as B
import Data.IORef
import Data.Int (Int64)
import Data.Maybe (fromJust, isNothing)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Data.UUID (UUID)
import Database.PostgreSQL.Simple
import Infrastructure.DB.RoleComposition
import Infrastructure.DB.RolePool (PoolState (leasedWork))
import Infrastructure.HTTP.ProductionArchiveKey
import Infrastructure.HTTP.ProductionArchiveTransport
import Modules.Identity.Context
import Modules.Sync.Cursor (mkCursorSecret)
import Modules.Writing.Domain
import qualified Network.Wai as Wai
import ProductionEntryHttpSpec (withLoopbackServer, withObservationFile)
import ProductionLabHarness
import qualified RoleReadinessSpec as ReadinessLab
import System.Process (callProcess)
import System.Timeout (timeout)
import Test.Hspec hiding (context, pending)
import Text.Printf (printf)

archiveKey :: ArchiveServiceKey
archiveKey = fromJust (mkArchiveServiceKey "archive-lab" (B.replicate 64 99))

labOwner :: Int -> AccountId
labOwner n = fromJust (mkAccountId (T.pack (printf "00000000-0000-4000-8000-%012d" (200000 + n))))

labToken :: T.Text -> Int -> T.Text
labToken lane n = T.pack (show (hash (TE.encodeUtf8 ("typed-tenant-020-" <> lane <> "-" <> T.pack (show n))) :: Digest SHA256))

roleName :: RoleLane -> T.Text
roleName ArchiveLane = "mt_context_prod_app"
roleName BearerLane = "mt_context_prod_bearer"
roleName EntryLane = "mt_context_prod_entry"

plan :: RoleLane -> Int -> (Connection -> IO Bool) -> RolePlan
plan lane capacity = fromJust . mkRolePlan (roleName lane) capacity (openRole (roleName lane))

labPolicy :: ReadinessPolicy
labPolicy = fromJust (mkReadinessPolicy 150 1000)

labComposition :: RolePlan -> PoolComposition
labComposition archive = fromJust (mkPoolComposition 12 3 "mt_genesis_lab" archive (plan BearerLane 1 (ReadinessLab.scopeProbe BearerLane)) (plan EntryLane 1 (ReadinessLab.scopeProbe EntryLane)))

within :: Int -> IO a -> IO a
within micros action = do
  result <- timeout micros action
  maybe (fail "synthetic archive HTTP synchronization deadline exceeded") pure result

waitFor :: Int -> IO Bool -> IO ()
waitFor micros condition = within micros loop
  where
    loop = do
      ready <- condition
      unless ready (threadDelay 10000 >> loop)

waitReady :: ReadinessMonitor -> ReadinessStatus -> IO ()
waitReady monitor wanted = waitFor 5000000 ((== wanted) . readinessStatus <$> readinessSnapshot monitor)

-- Test-only observation of first actual body read: after real service key,
-- narrow bearer verification released, work admission and archive checkout.
-- No credentials, original bytes or headers written; only allowed labels.
observeBody :: MVar () -> FilePath -> Wai.Application -> Wai.Application
observeBody lock marker application incoming respond =
  case [value | (name, value) <- Wai.requestHeaders incoming, name == "X-Archive-Lab-Observe"] of
    [label] | label `elem` ["hold-one", "hold-two", "revoke", "abort"] -> do
      seen <- newMVar False
      let stripped = incoming {Wai.requestHeaders = filter ((/= "X-Archive-Lab-Observe") . fst) (Wai.requestHeaders incoming)}
          nextChunk = do
            modifyMVar_ seen $ \already -> do
              unless already (withMVar lock (\_ -> B.appendFile marker (label <> "\n")))
              pure True
            Wai.getRequestBodyChunk stripped
      application (Wai.setRequestBodyChunks nextChunk stripped) respond
    _ -> application incoming respond

revokeDuringBody :: RolePools -> MVar () -> FilePath -> IO ()
revokeDuringBody pools lock marker = do
  waitFor 60000000 (withMVar lock (\_ -> elem "revoke" . B.split 10 <$> B.readFile marker))
  waitFor 2000000 $ (== 1) . leasedWork <$> lanePoolState pools ArchiveLane
  lanePoolState pools BearerLane >>= (\state -> leasedWork state `shouldBe` 0)
  -- Genuine independent narrow role and typed production revoke, not an
  -- operator bypass. Another valid token for this owner remains live.
  withRole (roleName BearerLane) $ \bearer -> do
    context <- authenticateProduction bearer (labToken "discoverable" 1) >>= expectContext
    accountId context `shouldBe` labOwner 1
    revokeProductionContext bearer context `shouldReturn` True
    authenticateProduction bearer (labToken "discoverable" 1) >>= (\result -> isNothing result `shouldBe` True)
    stillLive <- authenticateProduction bearer (labToken "initial" 1) >>= expectContext
    accountId stillLive `shouldBe` labOwner 1
  withMVar lock (\_ -> B.appendFile marker "revoked\n")

-- Both body witnesses have arrived from actual leased callbacks. Observe
-- independent role counts and released bearer work before the third request.
witnessSaturation :: RolePools -> MVar () -> FilePath -> IO ()
witnessSaturation pools lock marker = do
  waitFor
    60000000
    ( withMVar
        lock
        ( \_ -> do
            labels <- B.split 10 <$> B.readFile marker
            pure (all (`elem` labels) ["hold-one", "hold-two"])
        )
    )
  lanePoolState pools ArchiveLane >>= (\state -> leasedWork state `shouldBe` 2)
  lanePoolState pools BearerLane >>= (\state -> leasedWork state `shouldBe` 0)
  withSyntheticAdmin $ \admin -> do
    rows <- query_ admin "SELECT usename,count(*) FROM pg_stat_activity WHERE datname=current_database() AND backend_type='client backend' AND usename IN ('mt_context_prod_app','mt_context_prod_bearer','mt_context_prod_entry') GROUP BY usename ORDER BY usename" :: IO [(T.Text, Int64)]
    rows `shouldBe` [("mt_context_prod_app", 3), ("mt_context_prod_bearer", 2), ("mt_context_prod_entry", 1)]
  withMVar lock (\_ -> B.appendFile marker "leases-observed\n")

-- Temporary entitlement mutation confined to guarded disposable owner 2,
-- owner lock ordered and exact timestamp restored even on test failure.
withExpiredFixtureEntitlement :: Connection -> IO a -> IO a
withExpiredFixtureEntitlement admin action = do
  let owner = accountUUID (labOwner 2)
      lockOwner = void (query admin "SELECT owner_id::text FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only owner) :: IO [Only T.Text])
  old <- query admin "SELECT valid_until FROM genesis.entitlements WHERE owner_id=? AND entitlement='cloud_sync'" (Only owner) :: IO [Only UTCTime]
  deadline <- case old of
    [Only actual] -> pure actual
    _ -> fail "missing synthetic cloud entitlement"
  let expire = withTransaction admin $ do
        lockOwner
        execute admin "UPDATE genesis.entitlements SET valid_until=clock_timestamp()-interval '1 second' WHERE owner_id=? AND entitlement='cloud_sync'" (Only owner) `shouldReturn` 1
      restore = withTransaction admin $ do
        lockOwner
        execute admin "UPDATE genesis.entitlements SET valid_until=? WHERE owner_id=? AND entitlement='cloud_sync'" (deadline, owner) `shouldReturn` 1
  bracket_ expire restore action

baselineCounts :: Connection -> AccountId -> IO (Int64, Int64, Int64, Int64)
baselineCounts admin owner = do
  rows <- query admin "SELECT sync_seq,(SELECT count(*) FROM genesis.originals WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.operation_receipts WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.changes WHERE owner_id=a.owner_id) FROM genesis.accounts a WHERE owner_id=?" (Only (accountUUID owner)) :: IO [(Int64, Int64, Int64, Int64)]
  case rows of
    [actual] -> pure actual
    _ -> fail "missing synthetic archive owner"

-- The exact new payloads are known independently of the Python HTTP driver.
-- All prior synthetic originals/receipt/state/change fingerprints must stay.
newText :: Int -> T.Text -> T.Text
newText owner label = "Synthetic HTTP owner " <> T.pack (show owner) <> " — " <> label <> "\r\n文字 e\x0301 😀\0" <> T.replicate 4300 "z"

newRequests :: Int -> [ArchiveRequest]
newRequests n = [request 230001 230001 (newText n "shared"), request (230010 + n) (230010 + n) (newText n "unique"), request (230020 + n) (230020 + n) (newText n "slow")]

retainedArchiveState :: Connection -> IO [[Only T.Text]]
retainedArchiveState admin =
  traverse
    (query_ admin)
    [ "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.originals t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000230000' AND '00000000-0000-4000-8000-000000230099'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.session_state t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000230000' AND '00000000-0000-4000-8000-000000230099'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,operation_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.operation_receipts t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000230000' AND '00000000-0000-4000-8000-000000230099'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,seq),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.changes t WHERE session_id NOT BETWEEN '00000000-0000-4000-8000-000000230000' AND '00000000-0000-4000-8000-000000230099'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.accounts t WHERE owner_id NOT IN ('00000000-0000-4000-8000-000000200001','00000000-0000-4000-8000-000000200002')",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.auth_sessions t WHERE token_hash<>sha256(convert_to(encode(sha256(convert_to('typed-tenant-020-discoverable-1','UTF8')),'hex'),'UTF8'))",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.prod_session_grants t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY credential_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.prod_credentials t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.alpha_session_grants t",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,entitlement),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.entitlements t"
    ]

assertHttpArchive :: Connection -> Int -> (Int64, Int64, Int64, Int64) -> Expectation
assertHttpArchive admin n (beforeSeq, beforeOriginals, beforeReceipts, beforeChanges) = do
  baselineCounts admin (labOwner n) `shouldReturn` (beforeSeq + 3, beforeOriginals + 3, beforeReceipts + 3, beforeChanges + 3)
  let requests = newRequests n
      owner = accountUUID (labOwner n)
  rows <- query admin "SELECT o.session_id,r.operation_id,o.original_utf8,encode(o.original_sha256,'hex'),o.archive_seq,c.seq,r.kind,c.kind,c.resource_revision, r.change_seq=o.archive_seq AND r.receipt = jsonb_build_object('accountId',r.owner_id::text,'sessionId',r.session_id::text,'operationId',r.operation_id::text,'schemaVersion',1,'textSha256',encode(o.original_sha256,'hex'),'completedAt',to_char(o.completed_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.MS\"Z\"'),'originalRevision','1','changeSequence',r.change_seq::text,'result','archived') FROM genesis.originals o JOIN genesis.operation_receipts r USING(owner_id,session_id) JOIN genesis.changes c USING(owner_id,session_id) WHERE o.owner_id=? AND o.session_id BETWEEN '00000000-0000-4000-8000-000000230000' AND '00000000-0000-4000-8000-000000230099' ORDER BY o.archive_seq" (Only owner) :: IO [(UUID, UUID, B.ByteString, T.Text, Int64, Int64, T.Text, T.Text, Int64, Bool)]
  let expected seqNo req =
        let bytes = originalBytes (arOriginal req)
            digest = T.pack (show (hash bytes :: Digest SHA256))
         in (sessionUUID (arSession req), operationUUID (arOperation req), bytes, digest, seqNo, seqNo, "archive", "archived", 1, True)
  rows `shouldBe` zipWith expected [beforeSeq + 1 ..] requests

assertNamespaceDonors :: IO ()
assertNamespaceDonors = do
  withRole "mt_auth" $ \ordinary -> void (authenticate ordinary (T.replicate 64 "O") >>= expectContext)
  withRole "mt_context_alpha_auth" $ \alpha -> void (authenticateHosted alpha (T.replicate 64 "K") >>= expectContext)
  withRole (roleName BearerLane) $ \production -> do
    forM_ [T.replicate 64 "O", T.replicate 64 "K", T.replicate 64 "X"] (\token -> authenticateProduction production token >>= (\result -> isNothing result `shouldBe` True))
    forM_ [1, 2] $ \n -> do
      a <- authenticateProduction production (labToken "initial" n) >>= expectContext
      b <- authenticateProduction production (labToken "discoverable" n) >>= expectContext
      accountId a `shouldBe` labOwner n
      accountId b `shouldBe` labOwner n

productionArchiveHttpSpec :: Spec
productionArchiveHttpSpec = describe "disabled scoped internal production archive HTTP" $ do
  it "validates separate active archive key and bounded reviewed transport limits" $ do
    isNothing (mkArchiveServiceKey "" (B.replicate 64 99)) `shouldBe` True
    isNothing (mkArchiveServiceKey "UPPER" (B.replicate 64 99)) `shouldBe` True
    isNothing (mkArchiveServiceKey "archive" (B.replicate 63 99)) `shouldBe` True
    isNothing (mkArchiveServiceKey "archive" (B.replicate 64 67)) `shouldBe` True
    isNothing (mkArchiveLimits 3700000 3800000) `shouldBe` False
    isNothing (mkArchiveLimits 3700001 3800000) `shouldBe` True
    isNothing (mkArchiveLimits 3700000 3800001) `shouldBe` True
    isNothing (mkArchiveLimits 3700000 8192) `shouldBe` True
  it "serves real two-owner internal archive/receipt/sync with key scope, bounded body, revalidation and independent readiness" $
    withSyntheticAdmin $ \admin -> do
      assertNamespaceDonors
      beforeA <- baselineCounts admin (labOwner 1)
      beforeB <- baselineCounts admin (labOwner 2)
      retainedBefore <- retainedArchiveState admin
      probeFailure <- newIORef False
      probeCalls <- newIORef (0 :: Int)
      pending <- newIORef Nothing
      let archiveProbe connection = do
            modifyIORef' probeCalls (+ 1)
            scoped <- ReadinessLab.scopeProbe ArchiveLane connection
            denied <- readIORef probeFailure
            block <- atomicModifyIORef' pending (\value -> (Nothing, value))
            case block of
              Nothing -> pure ()
              Just (started, release) -> putMVar started () >> takeMVar release
            pure (scoped && not denied)
          archive = plan ArchiveLane 2 archiveProbe
          cursor = fromJust (mkCursorSecret (B.replicate 32 71))
          limits = fromJust (mkArchiveLimits 3700000 (14 * 1024))
      withRoleComposition (labComposition archive) $ \pools -> withReadinessMonitor labPolicy pools $ \monitor -> do
        waitReady monitor Ready
        application <- productionArchiveApplication archiveKey limits pools monitor cursor
        lock <- newMVar ()
        withObservationFile $ \marker -> withLoopbackServer (observeBody lock marker application) $ \port -> do
          withAsync (witnessSaturation pools lock marker) $ \witness -> withAsync (revokeDuringBody pools lock marker) $ \revoker -> do
            callProcess "python3" ["test/prod-archive-http.py", show port, marker]
            within 5000000 (wait witness)
            within 5000000 (wait revoker)
          withExpiredFixtureEntitlement admin (callProcess "python3" ["test/prod-archive-http.py", show port, marker, "entitlement"])
          forM_ [ArchiveLane, BearerLane, EntryLane] (\lane -> waitFor 5000000 ((== 0) . leasedWork <$> lanePoolState pools lane))
          -- A deliberate negative completed probe is availability failure,
          -- not a server-down claim. The actual NOLOGIN test is separate.
          writeIORef probeFailure True
          waitReady monitor NotReadyUnavailable
          callProcess "python3" ["test/prod-archive-http.py", show port, marker, "ready", "503"]
          writeIORef probeFailure False
          waitReady monitor Ready
          started <- newEmptyMVar
          release <- newEmptyMVar :: IO (MVar ())
          writeIORef pending (Just (started, release))
          within 5000000 (takeMVar started)
          waitReady monitor NotReadyUnknown
          beforeCalls <- readIORef probeCalls
          let rolePids = query_ admin "SELECT usename,pid FROM pg_stat_activity WHERE datname=current_database() AND backend_type='client backend' AND usename IN ('mt_context_prod_app','mt_context_prod_bearer','mt_context_prod_entry') ORDER BY usename,pid" :: IO [(T.Text, Int)]
          beforePids <- rolePids
          callProcess "python3" ["test/prod-archive-http.py", show port, marker, "ready", "503", "100"]
          readIORef probeCalls `shouldReturn` beforeCalls
          rolePids `shouldReturn` beforePids
          putMVar release ()
          waitReady monitor Ready
          callProcess "python3" ["test/prod-archive-http.py", show port, marker, "ready", "200"]
      assertHttpArchive admin 1 beforeA
      assertHttpArchive admin 2 beforeB
      retainedArchiveState admin >>= (`shouldBe` retainedBefore)
      -- No extra row for any denied/overload/timeout/aborted/revoked request.
      total <- query_ admin "SELECT count(*) FROM genesis.originals WHERE session_id BETWEEN '00000000-0000-4000-8000-000000230000' AND '00000000-0000-4000-8000-000000230099'" :: IO [Only Int64]
      total `shouldBe` [Only 6]
      revoked <- query_ admin "SELECT count(*) FROM genesis.auth_sessions WHERE owner_id='00000000-0000-4000-8000-000000200001' AND token_hash=sha256(convert_to(encode(sha256(convert_to('typed-tenant-020-discoverable-1','UTF8')),'hex'),'UTF8')) AND revoked_at IS NOT NULL" :: IO [Only Int64]
      revoked `shouldBe` [Only 1]
      putStrLn "PASS independent exact six HTTP originals/receipt/change rows with unchanged prior synthetic archive fingerprints"

  it "sanitizes a wrong archive connector identity without falling back or creating an original" $
    withSyntheticAdmin $ \admin -> do
      priorCounts <- baselineCounts admin (labOwner 1)
      withRole (roleName BearerLane) $ \bearer -> do
        valid <- authenticateProduction bearer (labToken "initial" 1) >>= expectContext
        accountId valid `shouldBe` labOwner 1
      let wrong = fromJust (mkRolePlan (roleName ArchiveLane) 2 (openRole (roleName BearerLane)) (ReadinessLab.scopeProbe ArchiveLane))
          cursor = fromJust (mkCursorSecret (B.replicate 32 71))
          limits = fromJust (mkArchiveLimits 3700000 (14 * 1024))
      withRoleComposition (labComposition wrong) $ \pools -> withReadinessMonitor labPolicy pools $ \monitor -> do
        waitReady monitor NotReadyUnavailable
        application <- productionArchiveApplication archiveKey limits pools monitor cursor
        withObservationFile $ \marker -> withLoopbackServer application $ \port ->
          callProcess "python3" ["test/prod-archive-http.py", show port, marker, "wrong-role"]
      baselineCounts admin (labOwner 1) `shouldReturn` priorCounts
      denied <- query_ admin "SELECT count(*) FROM genesis.originals WHERE session_id='00000000-0000-4000-8000-000000230093'" :: IO [Only Int64]
      denied `shouldBe` [Only 0]
