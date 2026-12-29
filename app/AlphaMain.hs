{-# LANGUAGE OverloadedStrings #-}

-- Hosted executable: no synthetic mailbox, login-link transport, fixture,
-- static owner credential, migration runner or development fallback.
module Main (main) where

import Control.Concurrent.MVar
import Control.Exception (bracketOnError)
import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import Data.String (fromString)
import qualified Data.Text as T
import Database.PostgreSQL.Simple
import Infrastructure.DB.ConnectionSlot (tryUseConnection, withDatabaseSlot)
import Infrastructure.HTTP.HostedAPI (hostedApplication, mkHostedServiceKey)
import Modules.Sync.Cursor (mkCursorSecret)
import Network.Socket (SockAddr)
import Network.Wai.Handler.Warp
import System.Environment (lookupEnv)
import System.FilePath ((</>))
import System.Posix.Signals (Handler (Catch), installHandler, sigINT, sigTERM)
import Text.Read (readMaybe)

data RuntimeConfig = RuntimeConfig
  { secretDirectory :: FilePath,
    databaseHost :: String,
    databasePort :: Int,
    listenHost :: String,
    listenPort :: Int
  }

main :: IO ()
main = do
  config <- loadRuntimeConfig
  serviceBytes <- readHexSecret config "alpha_service.key"
  cursorBytes <- readHexSecret config "alpha_cursor.key"
  appPassword <- readHexSecret config "alpha_app.password"
  authPassword <- readHexSecret config "alpha_auth.password"
  unless
    (distinctSecrets [serviceBytes, cursorBytes, appPassword, authPassword])
    (fail "hosted configuration requires separate secrets")
  key <- maybe (fail "invalid hosted service credential") pure (mkHostedServiceKey serviceBytes)
  cursor <- maybe (fail "invalid hosted cursor key") pure (mkCursorSecret cursorBytes)
  settings <- hostedSettings config
  withDatabaseSlot (connectAlpha config "alpha_auth" authPassword) $ \auth ->
    withDatabaseSlot (connectAlpha config "alpha_app" appPassword) $ \archive -> do
      -- Fail startup closed if an operator has not provisioned the isolated,
      -- single owner and narrowly scoped database roles.
      authReady <- tryUseConnection auth (const (pure True))
      archiveReady <- tryUseConnection archive (const (pure True))
      unless (authReady == Just True && archiveReady == Just True) (fail "hosted database unavailable")
      application <- hostedApplication key auth archive cursor
      putStrLn "Hosted Alpha listener ready"
      runSettings settings application

loadRuntimeConfig :: IO RuntimeConfig
loadRuntimeConfig = do
  directory <- envOr "MT_ALPHA_SECRET_DIR" "/run/secrets"
  dbHost <- envOr "MT_ALPHA_DB_HOST" "db"
  dbPort <- parsePort =<< envOr "MT_ALPHA_DB_PORT" "5432"
  bind <- envOr "MT_ALPHA_BIND" "0.0.0.0"
  port <- parsePort =<< envOr "MT_ALPHA_HTTP_PORT" "8789"
  unless (dbHost == "db" || dbHost == "127.0.0.1") (fail "invalid isolated database hostname")
  unless (bind == "0.0.0.0" || bind == "127.0.0.1") (fail "invalid hosted bind")
  unless (port /= dbPort) (fail "hosted HTTP and database ports must differ")
  pure (RuntimeConfig directory dbHost dbPort bind port)

envOr :: String -> String -> IO String
envOr name fallback = maybe fallback id <$> lookupEnv name

parsePort :: String -> IO Int
parsePort raw = case readMaybe raw of
  Just port | port >= 1024 && port <= 65535 -> pure port
  _ -> fail "invalid hosted port"

readHexSecret :: RuntimeConfig -> FilePath -> IO B.ByteString
readHexSecret config filename = do
  raw <- B.readFile (secretDirectory config </> filename)
  let bytes = maybe raw id (B.stripSuffix "\n" raw)
      isHex character = (character >= 'a' && character <= 'f') || (character >= '0' && character <= '9')
  unless
    (B.length bytes == 64 && BC.all isHex bytes)
    (fail "invalid hosted secret file")
  pure bytes

distinctSecrets :: [B.ByteString] -> Bool
distinctSecrets [] = True
distinctSecrets (first : rest) = all (/= first) rest && distinctSecrets rest

connectAlpha :: RuntimeConfig -> String -> B.ByteString -> IO Connection
connectAlpha config role password =
  bracketOnError
    ( connectPostgreSQL
        ( "host="
            <> BC.pack (databaseHost config)
            <> " port="
            <> BC.pack (show (databasePort config))
            <> " dbname=mt_genesis_alpha user="
            <> BC.pack role
            <> " connect_timeout=3 sslmode=disable password="
            <> password
        )
    )
    close
    $ \connection -> do
      rows <-
        query_
          connection
          ( "SELECT current_database(), current_user, genesis.alpha_owner_id() IS NOT NULL, "
              <> "NOT (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls), "
              <> "NOT pg_has_role(current_user,'genesis_auth','member') "
              <> "FROM pg_roles WHERE rolname=current_user"
          ) ::
          IO [(T.Text, T.Text, Bool, Bool, Bool)]
      unless
        (rows == [("mt_genesis_alpha", T.pack role, True, True, True)])
        (fail "refusing unexpected hosted database or role")
      pure connection

hostedSettings :: RuntimeConfig -> IO Settings
hostedSettings config = do
  peers <- newMVar ([] :: [SockAddr])
  let admit peer = modifyMVar peers $ \active ->
        if length active < 16 then pure (peer : active, True) else pure (active, False)
      remove peer = modifyMVar_ peers (pure . filter (/= peer))
      install shutdown = do
        _ <- installHandler sigINT (Catch shutdown) Nothing
        _ <- installHandler sigTERM (Catch shutdown) Nothing
        pure ()
  pure $
    setHost (fromString (listenHost config)) $
      setPort (listenPort config) $
        setOnOpen admit $
          setOnClose remove $
            setTimeout 5 $
              setGracefulShutdownTimeout (Just 5) $
                setInstallShutdownHandler install $
                  -- Never emit request headers, tokens, SQL diagnostics or manuscripts.
                  setOnException (\_ _ -> pure ()) defaultSettings
