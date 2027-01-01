{-# LANGUAGE OverloadedStrings #-}

-- Actual isolated IPv4 loopback server and synthetic internal key rotation.
-- No deployable executable, no production account/network configuration.
module ProductionEntryHttpSpec (productionEntryHttpSpec, withLoopbackServer, withObservationFile) where

import Control.Concurrent.Async (wait, withAsync)
import Control.Concurrent.MVar
import Control.Exception (bracket, onException)
import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import Data.Int (Int64)
import Data.Maybe (fromJust, isNothing)
import Data.Time (addUTCTime, getCurrentTime)
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Database.PostgreSQL.Simple
import Infrastructure.DB.ConnectionSlot (withDatabaseSlot)
import Infrastructure.HTTP.ProductionEntryKey
import Infrastructure.HTTP.ProductionEntryTransport
import Network.Socket hiding (close)
import qualified Network.Socket as Socket
import qualified Network.Wai
import Network.Wai.Handler.Warp
import ProductionLabHarness (openRole, withSyntheticAdmin)
import System.Directory (removeFile)
import System.IO (hClose, openBinaryTempFile)
import System.Process (callProcess)
import System.Timeout (timeout)
import Test.Hspec

activeKey, previousKey :: EntryServiceKey
activeKey = fromJust (mkEntryServiceKey "entry-active" (B.replicate 64 97))
previousKey = fromJust (mkEntryServiceKey "entry-previous" (B.replicate 64 98))

withLoopbackServer :: Network.Wai.Application -> (Int -> IO a) -> IO a
withLoopbackServer application action =
  bracket (socket AF_INET Stream defaultProtocol) Socket.close $ \listener -> do
    bind listener (SockAddrInet 0 (tupleToHostAddress (127, 0, 0, 1)))
    listen listener 16
    address <- getSocketName listener
    port <- case address of
      SockAddrInet portNumber boundAddress
        | boundAddress == tupleToHostAddress (127, 0, 0, 1) -> pure (fromIntegral portNumber)
      _ -> fail "entry test listener is not IPv4 loopback"
    ready <- newEmptyMVar
    shutdownSignal <- newEmptyMVar
    let settings =
          setBeforeMainLoop
            (putMVar ready ())
            ( setGracefulShutdownTimeout
                (Just 5)
                (setInstallShutdownHandler (putMVar shutdownSignal) (setTimeout 5 (setOnException (\_ _ -> pure ()) defaultSettings)))
            )
    withAsync (runSettingsSocket settings listener application) $ \server -> do
      initialized <- timeout 3000000 (takeMVar ready >> takeMVar shutdownSignal)
      stop <- maybe (fail "entry test listener not initialized") pure initialized
      let stopAndWait = do
            stop
            drained <- timeout 7000000 (wait server)
            unless (drained == Just ()) (fail "entry test listener did not stop")
      result <- onException (action port) stopAndWait
      stopAndWait
      pure result

-- Test-only observation of the first actual body read, after the production
-- application has authorized the request and acquired an admission permit.
-- Strip the synthetic observation header before passing the request to WAI.
-- File contains only test labels and UTC timestamps, never body/key/token.
observeBodyRead :: MVar () -> FilePath -> Network.Wai.Application -> Network.Wai.Application
observeBodyRead appendLock marker application request respond =
  case [value | (name, value) <- Network.Wai.requestHeaders request, name == "X-Entry-Lab-Observe"] of
    [label] | elem label ["previous", "active"] -> do
      seen <- newMVar False
      let stripped = request {Network.Wai.requestHeaders = filter ((/= "X-Entry-Lab-Observe") . fst) (Network.Wai.requestHeaders request)}
          nextChunk = do
            modifyMVar_ seen $ \already -> do
              unless already $ do
                observed <- getCurrentTime
                let millis = floor (utcTimeToPOSIXSeconds observed * 1000) :: Integer
                withMVar appendLock $ \_ -> B.appendFile marker (label <> " " <> BC.pack (show millis) <> "\n")
              pure True
            Network.Wai.getRequestBodyChunk stripped
      application (Network.Wai.setRequestBodyChunks nextChunk stripped) respond
    _ -> application request respond

withObservationFile :: (FilePath -> IO a) -> IO a
withObservationFile = bracket create removeFile
  where
    create = do
      (path, handle) <- openBinaryTempFile "/tmp" "mt-entry-body-observation."
      hClose handle
      pure path

assertKeyShape :: Spec
assertKeyShape =
  it "requires canonical separate entry keys and bounded absolute previous-key overlap" $ do
    now <- getCurrentTime
    shouldBe (isNothing (mkEntryServiceKey "" (B.replicate 64 97))) True
    shouldBe (isNothing (mkEntryServiceKey "UPPER" (B.replicate 64 97))) True
    shouldBe (isNothing (mkEntryServiceKey "entry" (B.replicate 63 97))) True
    shouldBe (isNothing (mkEntryServiceKey "entry" (B.replicate 64 65))) True
    shouldBe (isNothing (mkEntryKeyRing now activeKey (Just (previousKey, addUTCTime 600 now)))) False
    shouldBe (isNothing (mkEntryKeyRing now activeKey (Just (previousKey, addUTCTime 601 now)))) True
    shouldBe (isNothing (mkEntryKeyRing now activeKey (Just (previousKey, now)))) True
    shouldBe (isNothing (mkEntryKeyRing now activeKey (Just (activeKey, addUTCTime 1 now)))) True
    let sameId = fromJust (mkEntryServiceKey "entry-active" (B.replicate 64 98))
        sameSecret = fromJust (mkEntryServiceKey "entry-distinct" (B.replicate 64 97))
    shouldBe (isNothing (mkEntryKeyRing now activeKey (Just (sameId, addUTCTime 10 now)))) True
    shouldBe (isNothing (mkEntryKeyRing now activeKey (Just (sameSecret, addUTCTime 10 now)))) True
    shouldBe (isNothing (mkEntryKeyRing now activeKey Nothing)) False

assertTransportState :: Connection -> Expectation
assertTransportState admin = do
  -- No raw credential/secret: exact committed/rolled-back synthetic rows.
  rows <- query_ admin "SELECT owner_id::text,(SELECT count(*) FROM genesis.prod_credentials WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.auth_sessions WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.prod_session_grants WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.prod_onboarding_grants WHERE owner_id=a.owner_id AND consumed_at IS NOT NULL) FROM genesis.accounts a WHERE owner_id IN ('00000000-0000-4000-8000-000000002201','00000000-0000-4000-8000-000000002202') ORDER BY owner_id" :: IO [(String, Int64, Int64, Int64, Int64)]
  shouldBe rows [("00000000-0000-4000-8000-000000002201", 1, 2, 2, 1), ("00000000-0000-4000-8000-000000002202", 0, 0, 0, 0)]
  expiredBinding <- query_ admin "SELECT count(*) FROM genesis.prod_ceremonies WHERE browser_binding_hash=sha256(convert_to('minimaltype.prod.browser-binding.v1','UTF8')||decode('00'||repeat('66',32),'hex'))" :: IO [Only Int64]
  shouldBe expiredBinding [Only 0]
  framingBinding <- query_ admin "SELECT count(*) FROM genesis.prod_ceremonies WHERE browser_binding_hash=sha256(convert_to('minimaltype.prod.browser-binding.v1','UTF8')||decode('00'||repeat('67',32),'hex'))" :: IO [Only Int64]
  shouldBe framingBinding [Only 0]
  faultTicket <- query_ admin "SELECT count(*) FROM genesis.prod_ceremonies WHERE owner_id='00000000-0000-4000-8000-000000002202' AND browser_binding_hash=sha256(convert_to('minimaltype.prod.browser-binding.v1','UTF8')||decode('00'||repeat('72',32),'hex')) AND purpose='register-onboard' AND used_at IS NULL AND attempt_count=0" :: IO [Only Int64]
  shouldBe faultTicket [Only 1]
  successfulTickets <- query_ admin "SELECT count(*) FROM genesis.prod_ceremonies WHERE browser_binding_hash=sha256(convert_to('minimaltype.prod.browser-binding.v1','UTF8')||decode('00'||repeat('70',32),'hex')) AND purpose IN ('register-onboard','authenticate') AND used_at IS NOT NULL AND attempt_count=1" :: IO [Only Int64]
  shouldBe successfulTickets [Only 2]

productionEntryHttpSpec :: Spec
productionEntryHttpSpec = describe "disabled internal production entry transport" $ do
  assertKeyShape
  it "serves only exact scoped internal DTOs with committed grant, absolute key expiry and bounded admission" $
    withSyntheticAdmin $ \admin ->
      withDatabaseSlot (openRole "mt_context_prod_entry") $ \slot -> do
        now <- getCurrentTime
        let expires = addUTCTime 12 now
            rotatingRing = fromJust (mkEntryKeyRing now activeKey (Just (previousKey, expires)))
            replacementRing = fromJust (mkEntryKeyRing now activeKey Nothing)
            deadlineMillis = floor (utcTimeToPOSIXSeconds expires * 1000) :: Integer
        rotating <- productionEntryApplication rotatingRing slot
        replacement <- productionEntryApplication replacementRing slot
        appendLock <- newMVar ()
        withObservationFile $ \marker ->
          withLoopbackServer (observeBodyRead appendLock marker rotating) $ \firstPort ->
            withLoopbackServer replacement $ \secondPort ->
              callProcess "python3" ["test/prod-entry-http.py", show firstPort, show secondPort, show deadlineMillis, marker]
        assertTransportState admin
