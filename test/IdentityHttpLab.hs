{-# LANGUAGE OverloadedStrings #-}

-- This executable is a synthetic test suite, not a deployable service.
module Main (main) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (wait, withAsync)
import Control.Concurrent.MVar (modifyMVar, modifyMVar_, newEmptyMVar, newMVar, putMVar, takeMVar)
import Control.Exception (bracket, bracketOnError, finally, onException)
import Control.Monad (unless, when)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as BL
import qualified Data.Text as T
import Database.PostgreSQL.Simple
import Infrastructure.DB.ConnectionSlot (withDatabaseSlot)
import Infrastructure.HTTP.PrivateAPI (privateApplication)
import Modules.Identity.Login (ChallengeDelivery, deliveryEmail, deliveryToken)
import Modules.Identity.Token (mkRateLimitSecret)
import Modules.Sync.Cursor (mkCursorSecret)
import Network.Socket hiding (close)
import qualified Network.Socket as Socket
import qualified Network.Socket.ByteString as SocketBytes
import qualified Network.Wai
import Network.Wai.Handler.Warp
import System.Directory (doesFileExist, removeFile)
import System.Environment (getArgs, getExecutablePath)
import System.IO
import System.Process (callProcess)
import System.Timeout (timeout)

main :: IO ()
main = do
  arguments <- getArgs
  case arguments of
    [] -> withLabConnection "mt_app" $ \appConnection -> do
      resetLab appConnection
      runIdentityLab `finally` resetLab appConnection
    ["--snapshot-restart"] -> withIdentityApplication $ \application _ ->
      withLoopbackServer application $ \port -> do
        print port
        hFlush stdout
        _ <- getLine
        pure ()
    _ -> fail "unsupported synthetic lab command"

runIdentityLab :: IO ()
runIdentityLab =
  withIdentityApplication $ \application mailboxPath -> do
    executable <- getExecutablePath
    withLoopbackServer application $ \port ->
      callProcess "python3" ["test/identity_http.py", show port, mailboxPath, executable]

withIdentityApplication :: (Network.Wai.Application -> FilePath -> IO a) -> IO a
withIdentityApplication action =
  withDatabaseSlot (connectLab "mt_auth" "mt_http_auth") $ \slot ->
    withDatabaseSlot (connectLab "mt_app" "mt_http_archive") $ \archiveSlot ->
      bracket (openBinaryTempFile "/tmp" "mt-synthetic-mail.") closeMailbox $ \(mailboxPath, mailbox) -> do
        rateSecret <- maybe (fail "synthetic rate key invalid") pure (mkRateLimitSecret (B.replicate 32 19))
        cursorSecret <- maybe (fail "synthetic cursor key invalid") pure (mkCursorSecret (B.replicate 32 29))
        application <- privateApplication "minimaltype-backend.invalid" slot archiveSlot rateSecret cursorSecret (captureMail mailboxPath mailbox)
        action application mailboxPath

withLabConnection :: B.ByteString -> (Connection -> IO a) -> IO a
withLabConnection role = bracket (connectLab role "mt_http_reset") close

connectLab :: B.ByteString -> B.ByteString -> IO Connection
connectLab role name =
  bracketOnError
    (connectPostgreSQL ("host=127.0.0.1 port=58717 dbname=mt_genesis_lab sslmode=disable connect_timeout=3 user=" <> role <> " application_name=" <> name))
    close
    $ \connection -> do
      markers <- query_ connection "SELECT current_database(), current_user, marker FROM public.lab_marker" :: IO [(T.Text, B.ByteString, T.Text)]
      unless (markers == [("mt_genesis_lab", role, "GENESIS_SYNTHETIC_LAB_ONLY")]) $
        fail "not the disposable identity HTTP lab"
      pure connection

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
    shutdownSignal <- newEmptyMVar
    -- Warp hooks bound admitted sockets including incomplete request headers.
    -- Track only admitted peer addresses so a rejected socket's close hook
    -- cannot accidentally refund somebody else's capacity.
    openPeers <- newMVar []
    let admitPeer peer = modifyMVar openPeers $ \peers ->
          if length peers < 16 then pure (peer : peers, True) else pure (peers, False)
        closePeer peer = modifyMVar_ openPeers (pure . filter (/= peer))
        settings = setOnOpen admitPeer (setOnClose closePeer transportSettings)
        transportSettings =
          setGracefulShutdownTimeout
            (Just 5)
            ( setInstallShutdownHandler
                (putMVar shutdownSignal)
                (setTimeout 5 (setOnException (\_ _ -> pure ()) defaultSettings))
            )
    withAsync (runSettingsSocket settings listener application) $ \server -> do
      installed <- timeout 3000000 (takeMVar shutdownSignal)
      stopServer <- maybe (fail "private server shutdown handler not installed") pure installed
      let stopAndWait = do
            stopServer
            drained <- timeout 7000000 (wait server)
            unless (drained == Just ()) (fail "private server did not shut down within deadline")
      result <- action port `onException` stopAndWait
      -- Keep an incomplete HTTP connection alive while initiating shutdown.
      -- The actual Warp graceful deadline must stop the server with it open.
      bracket
        (socket AF_INET Stream defaultProtocol)
        Socket.close
        ( \peer -> do
            Socket.connect peer (SockAddrInet (fromIntegral port) (tupleToHostAddress (127, 0, 0, 1)))
            SocketBytes.sendAll peer "GET /api/health HTTP/1.1\r\n"
            threadDelay 50000
            stopAndWait
        )
      putStrLn "PASS controlled private-server shutdown with incomplete client"
      pure result
  where
    closeSocket = Socket.close
