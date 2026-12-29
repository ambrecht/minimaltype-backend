{-# LANGUAGE OverloadedStrings #-}

-- This executable is a synthetic test suite, not a deployable service.
module Main (main) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (withAsync)
import Control.Concurrent.MVar (newMVar)
import Control.Exception (bracket, finally)
import Control.Monad (unless, when)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as BL
import qualified Data.Text as T
import Database.PostgreSQL.Simple
import Infrastructure.HTTP.PrivateAPI (privateApplication)
import Modules.Identity.Login (ChallengeDelivery, deliveryEmail, deliveryToken)
import Modules.Identity.Token (mkRateLimitSecret)
import Network.Socket hiding (close)
import qualified Network.Socket as Socket
import qualified Network.Wai
import Network.Wai.Handler.Warp
import System.Directory (doesFileExist, removeFile)
import System.IO
import System.Process (callProcess)
import System.Timeout (timeout)

main :: IO ()
main =
  withLabConnection "mt_app" $ \appConnection -> do
    resetLab appConnection
    runIdentityLab appConnection `finally` resetLab appConnection

runIdentityLab :: Connection -> IO ()
runIdentityLab appConnection =
  withLabConnection "mt_auth" $ \authConnection ->
    bracket (openBinaryTempFile "/tmp" "mt-synthetic-mail.") closeMailbox $ \(mailboxPath, mailbox) -> do
      slot <- newMVar authConnection
      secret <- maybe (fail "synthetic rate key invalid") pure (mkRateLimitSecret (B.replicate 32 19))
      archiveSlot <- newMVar appConnection
      let application = privateApplication "minimaltype-backend.invalid" slot archiveSlot secret (captureMail mailboxPath mailbox)
      withLoopbackServer application $ \port ->
        callProcess "python3" ["test/identity_http.py", show port, mailboxPath]

withLabConnection :: B.ByteString -> (Connection -> IO a) -> IO a
withLabConnection role action =
  bracket (connectPostgreSQL ("host=127.0.0.1 port=58717 dbname=mt_genesis_lab sslmode=disable connect_timeout=3 user=" <> role)) close $ \connection -> do
    markers <- query_ connection "SELECT current_database(), current_user, marker FROM public.lab_marker" :: IO [(T.Text, B.ByteString, T.Text)]
    unless (markers == [("mt_genesis_lab", role, "GENESIS_SYNTHETIC_LAB_ONLY")]) $
      fail "not the disposable identity HTTP lab"
    action connection

resetLab :: Connection -> IO ()
resetLab connection = do
  _ <- query_ connection "SELECT public.lab_reset()::text" :: IO [Only T.Text]
  pure ()

captureMail :: FilePath -> Handle -> ChallengeDelivery -> IO ()
captureMail mailboxPath mailbox delivery = do
  when (deliveryEmail delivery == "delivery-failure@example.invalid") $
    ioError (userError "synthetic delivery error: private diagnostic must not escape")
  BL.hPut mailbox (JSON.encode (JSON.object ["email" JSON..= deliveryEmail delivery, "token" JSON..= deliveryToken delivery]))
  B.hPut mailbox "\n"
  hFlush mailbox
  when (deliveryEmail delivery == "hold@example.invalid") $ do
    released <- timeout 5000000 (waitForRelease (mailboxPath <> ".release"))
    unless (released == Just ()) (ioError (userError "synthetic delivery timeout"))

waitForRelease :: FilePath -> IO ()
waitForRelease marker = do
  exists <- doesFileExist marker
  unless exists (threadDelay 20000 >> waitForRelease marker)

closeMailbox :: (FilePath, Handle) -> IO ()
closeMailbox (path, mailbox) =
  hClose mailbox `finally` do
    removeFile path
    let marker = path <> ".release"
    exists <- doesFileExist marker
    when exists (removeFile marker)

withLoopbackServer :: Network.Wai.Application -> (Int -> IO a) -> IO a
withLoopbackServer application action =
  bracket (socket AF_INET Stream defaultProtocol) closeSocket $ \listener -> do
    bind listener (SockAddrInet 0 (tupleToHostAddress (127, 0, 0, 1)))
    listen listener 16
    address <- getSocketName listener
    port <- case address of
      SockAddrInet portNumber boundAddress
        | boundAddress == tupleToHostAddress (127, 0, 0, 1) -> pure (fromIntegral portNumber)
      _ -> fail "identity test listener is not IPv4 loopback"
    let settings = setTimeout 5 (setOnException (\_ _ -> pure ()) defaultSettings)
    withAsync (runSettingsSocket settings listener application) (const (action port))
  where
    closeSocket = Socket.close
