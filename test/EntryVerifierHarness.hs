{-# LANGUAGE OverloadedStrings #-}

-- Explicit test-only dynamic loopback harness, never a deployed executable.
-- Only a newly generated private marked disposable state directory accepted.
module Main (main) where

import Control.Exception (bracket, bracketOnError)
import Control.Monad (unless, void)
import Data.Bits ((.&.))
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import Data.List (isPrefixOf)
import Data.Maybe (fromJust)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (getCurrentTime)
import Database.PostgreSQL.Simple
import Infrastructure.DB.ConnectionSlot (tryUseConnection, withDatabaseSlot)
import Infrastructure.HTTP.ProductionEntryKey
import Infrastructure.HTTP.ProductionEntryTransport
import Network.Socket hiding (close)
import qualified Network.Socket as Socket
import Network.Wai (Application)
import Network.Wai.Handler.Warp
import System.Directory (canonicalizePath)
import System.Environment (getArgs)
import System.FilePath (takeDirectory, takeFileName, (</>))
import System.Posix.Files
import System.Posix.Signals
import System.Posix.User (getEffectiveUserID)
import Text.Read (readMaybe)

data Harness = Harness FilePath Int B.ByteString B.ByteString B.ByteString

main :: IO ()
main = do
  args <- getArgs
  state <- case args of
    [path] -> loadHarness path
    _ -> fail "isolated harness requires one private state directory"
  withDatabaseSlot (connectEntry state) $ \slot -> do
    -- Confirm dedicated SCRAM role/fixture before opening listener.
    ready <- tryUseConnection slot (const (pure True))
    unless (ready == Just True) (fail "isolated entry slot unavailable")
    now <- getCurrentTime
    let Harness directory _ _ serviceKey _ = state
    key <- maybe (fail "invalid synthetic service credential") pure (mkEntryServiceKey "verifier-lab-entry" serviceKey)
    application <- productionEntryApplication (fromJust (mkEntryKeyRing now key Nothing)) slot
    serve directory application

loadHarness :: FilePath -> IO Harness
loadHarness raw = do
  directory <- canonicalizePath raw
  uid <- getEffectiveUserID
  status <- getSymbolicLinkStatus raw
  unless
    ( directory == raw
        && takeDirectory directory == "/tmp"
        && isPrefixOf "mt-entry-verifier." (takeFileName directory)
        && isDirectory status
        && fileOwner status == uid
        && fileMode status .&. 0o077 == 0
    )
    (fail "not the private disposable verifier directory")
  marker <- privateValue directory "marker"
  unless (marker == "GENESIS_SYNTHETIC_ENTRY_VERIFIER_ONLY") (fail "invalid verifier marker")
  portBytes <- privateValue directory "db-port"
  port <- case readMaybe (BC.unpack portBytes) of
    Just value | value >= 1024 && value <= 65535 -> pure value
    _ -> fail "invalid synthetic database port"
  password <- privateHex directory "entry.password"
  serviceKey <- privateHex directory "entry.key"
  nonce <- privateHex directory "nonce"
  pure (Harness directory port password serviceKey nonce)

privateValue :: FilePath -> FilePath -> IO B.ByteString
privateValue directory filename = do
  let path = directory </> filename
  canonical <- canonicalizePath path
  uid <- getEffectiveUserID
  status <- getSymbolicLinkStatus path
  unless
    ( canonical == path
        && isRegularFile status
        && fileOwner status == uid
        && fileMode status .&. 0o077 == 0
        && fileSize status > 0
        && fileSize status <= 256
    )
    (fail "invalid private verifier fixture file")
  raw <- B.readFile path
  pure (maybe raw id (B.stripSuffix "\n" raw))

privateHex :: FilePath -> FilePath -> IO B.ByteString
privateHex directory filename = do
  value <- privateValue directory filename
  unless
    (B.length value == 64 && BC.all (\c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) value)
    (fail "invalid synthetic verifier hex")
  pure value

connectEntry :: Harness -> IO Connection
connectEntry (Harness _ port password _ nonce) =
  bracketOnError
    (connectPostgreSQL ("host=127.0.0.1 port=" <> BC.pack (show port) <> " dbname=mt_genesis_entry_verifier user=mt_entry_verifier sslmode=disable connect_timeout=3 password=" <> password))
    close
    $ \connection -> do
      rows <- query_ connection "SELECT current_database(),current_user,host(inet_server_addr()),marker,nonce FROM public.verifier_lab_marker" :: IO [(T.Text, T.Text, T.Text, T.Text, T.Text)]
      unless
        (rows == [("mt_genesis_entry_verifier", "mt_entry_verifier", "127.0.0.1", "GENESIS_SYNTHETIC_ENTRY_VERIFIER_ONLY", TE.decodeUtf8 nonce)])
        (fail "wrong disposable verifier connection")
      pure connection

serve :: FilePath -> Application -> IO ()
serve directory application =
  bracket (socket AF_INET Stream defaultProtocol) Socket.close $ \listener -> do
    bind listener (SockAddrInet 0 (tupleToHostAddress (127, 0, 0, 1)))
    listen listener 16
    address <- getSocketName listener
    port <- case address of
      SockAddrInet portNumber boundAddress
        | boundAddress == tupleToHostAddress (127, 0, 0, 1) -> pure (fromIntegral portNumber :: Int)
      _ -> fail "not the isolated IPv4 verifier listener"
    let install stop = do
          void (installHandler sigTERM (Catch stop) Nothing)
          void (installHandler sigINT (Catch stop) Nothing)
        settings =
          setBeforeMainLoop
            (writeFile (directory </> "http-port") (show port <> "\n"))
            (setGracefulShutdownTimeout (Just 5) (setInstallShutdownHandler install (setTimeout 5 (setOnException (\_ _ -> pure ()) defaultSettings))))
    runSettingsSocket settings listener application
