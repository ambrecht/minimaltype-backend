{-# LANGUAGE OverloadedStrings #-}

-- Isolated backend runtime with a distinct database identity per profile.
-- Database migration, public ingress and provisioning run outside this executable.
module Main (main) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, race, wait, waitEither, withAsync)
import Control.Concurrent.MVar
import Control.Exception (SomeException, bracketOnError, try)
import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import Data.List (delete, isPrefixOf, nub, sort)
import Data.String (fromString)
import qualified Data.Text as T
import Data.Time (getCurrentTime)
import Database.PostgreSQL.Simple
import Infrastructure.DB.RoleComposition
import Infrastructure.HTTP.ProductionArchiveKey
import Infrastructure.HTTP.ProductionArchiveTransport
import Infrastructure.HTTP.ProductionEntryKey
import Infrastructure.HTTP.ProductionEntryTransport
import Infrastructure.HTTP.ProductionObservability
import Modules.Identity.ProductionEntry (mkEntryRateKey)
import Modules.Sync.Cursor (mkCursorSecret)
import Network.Socket (SockAddr)
import Network.Wai (Application)
import Network.Wai.Handler.Warp
import System.Environment (getEnvironment, lookupEnv)
import System.FilePath ((</>))
import System.Posix.Signals (Handler (Catch), installHandler, sigINT, sigTERM)
import Text.Read (readMaybe)

data Profile = Stage | Production
data Config = Config Profile FilePath String Int Int Int B.ByteString B.ByteString

database :: Profile -> T.Text
database Stage = "mt_genesis_production_stage"
database Production = "mt_genesis_production"

databaseMarker :: Profile -> T.Text
databaseMarker Stage = "MINIMALTYPE_PRODUCTION_STAGE_ONLY"
databaseMarker Production = "MINIMALTYPE_PRODUCTION"

main :: IO ()
main = do
  result <- try runCandidate :: IO (Either SomeException ())
  either (const (fail "production candidate stopped or unavailable")) pure result

runCandidate :: IO ()
runCandidate = do
  config@(Config profile _ _ _ entryPort archivePort entryId archiveId) <- loadConfig
  entryKey <- readSecret config "prod_entry.key"
  archiveKey <- readSecret config "prod_archive.key"
  cursorBytes <- readSecret config "prod_cursor.key"
  rateBytes <- readSecret config "prod_rate.key"
  appPassword <- readSecret config "prod_app.password"
  bearerPassword <- readSecret config "prod_bearer.password"
  entryPassword <- readSecret config "prod_entry.password"
  unless (length (nub [entryKey, archiveKey, cursorBytes, rateBytes, appPassword, bearerPassword, entryPassword]) == 7 && entryId /= archiveId) (fail "separate credentials required")
  activeEntry <- require (mkEntryServiceKey entryId entryKey)
  now <- getCurrentTime
  ring <- require (mkEntryKeyRing now activeEntry Nothing)
  archive <- require (mkArchiveServiceKey archiveId archiveKey)
  cursor <- require (mkCursorSecret cursorBytes)
  rate <- require (mkEntryRateKey rateBytes)
  archivePlan <- plan config "prod_stage_app" ["genesis_app", "genesis_prod_context_api"] 2 appPassword
  bearerPlan <- plan config "prod_stage_bearer" ["genesis_prod_bearer_api"] 1 bearerPassword
  entryPlan <- plan config "prod_stage_entry" ["genesis_prod_entry_api", "genesis_prod_lifecycle_api"] 1 entryPassword
  composition <- require (mkPoolComposition 12 3 (database profile) archivePlan bearerPlan entryPlan)
  policy <- require (mkReadinessPolicy 250 1500)
  limits <- require (mkArchiveLimits 3700000 3800000)
  withRoleComposition composition $ \pools -> withReadinessMonitor policy pools $ \monitor -> do
    awaitReady 100 monitor
    (entryApp, entryAdmission) <- productionEntryApplicationObserved rate ring pools
    (archiveApp, archiveAdmission) <- productionArchiveApplicationObserved archive limits pools monitor cursor
    entryMetrics <- newRequestMetrics
    archiveMetrics <- newRequestMetrics
    interval <- metricsInterval
    withProductionObservability interval pools monitor entryMetrics entryAdmission archiveMetrics archiveAdmission $
      serveCandidate entryPort archivePort (observeApplication entryMetrics entryApp) (observeApplication archiveMetrics archiveApp)

metricsInterval :: IO Int
metricsInterval = do
  value <- lookupEnv "MT_PROD_STAGE_METRICS_INTERVAL_MS"
  case value of
    Nothing -> pure 10000
    Just raw -> require $ case readMaybe raw of
      Just interval | interval >= 1000 && interval <= 60000 -> Just interval
      _ -> Nothing

serveCandidate :: Int -> Int -> Application -> Application -> IO ()
serveCandidate entryPort archivePort entryApp archiveApp = do
  stopped <- newEmptyMVar
  entryShutdown <- newEmptyMVar
  archiveShutdown <- newEmptyMVar
  let signal = do
        _ <- tryPutMVar stopped ()
        pure ()
  _ <- installHandler sigINT (Catch signal) Nothing
  _ <- installHandler sigTERM (Catch signal) Nothing
  entrySettings <- settings entryPort entryShutdown
  archiveSettings <- settings archivePort archiveShutdown
  withAsync (runSettings entrySettings entryApp) $ \entryWorker ->
    withAsync (runSettings archiveSettings archiveApp) $ \archiveWorker -> do
      link entryWorker
      link archiveWorker
      outcome <- race (takeMVar stopped) (waitEither entryWorker archiveWorker)
      case outcome of
        Right _ -> fail "candidate listener stopped"
        Left () -> do
          readMVar entryShutdown >>= id
          readMVar archiveShutdown >>= id
          wait entryWorker
          wait archiveWorker

require :: Maybe a -> IO a
require = maybe (fail "invalid production candidate configuration") pure

required :: String -> IO String
required name = lookupEnv name >>= require

loadConfig :: IO Config
loadConfig = do
  ambient <- getEnvironment
  unless (all (not . isPrefixOf "PG" . fst) ambient) (fail "ambient libpq configuration refused")
  enabled <- lookupEnv "MT_PROD_STAGE_ENABLE"
  productionEnabled <- lookupEnv "MT_PROD_RUNTIME_ENABLE"
  profile <- require $ case (enabled, productionEnabled) of
    (Just "1", Nothing) -> Just Stage
    (Just "0", Just "1") -> Just Production
    _ -> Nothing
  directory <- required "MT_PROD_STAGE_SECRET_DIR"
  host <- required "MT_PROD_STAGE_DB_HOST"
  dbPort <- parsePort =<< required "MT_PROD_STAGE_DB_PORT"
  entryPort <- parsePort =<< required "MT_PROD_STAGE_ENTRY_PORT"
  archivePort <- parsePort =<< required "MT_PROD_STAGE_ARCHIVE_PORT"
  entryId <- BC.pack <$> required "MT_PROD_STAGE_ENTRY_KEY_ID"
  archiveId <- BC.pack <$> required "MT_PROD_STAGE_ARCHIVE_KEY_ID"
  unless (host `elem` ["db", "127.0.0.1"] && length (nub [dbPort, entryPort, archivePort]) == 3 && not (null directory)) (fail "invalid runtime configuration")
  pure (Config profile directory host dbPort entryPort archivePort entryId archiveId)

parsePort :: String -> IO Int
parsePort raw = require $ case readMaybe raw of
  Just port | port >= 1024 && port <= 65535 -> Just port
  _ -> Nothing

readSecret :: Config -> FilePath -> IO B.ByteString
readSecret (Config _ directory _ _ _ _ _ _) name = do
  raw <- B.readFile (directory </> name)
  let bytes = maybe raw id (B.stripSuffix "\n" raw)
      hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
  unless (B.length bytes == 64 && BC.all hex bytes) (fail "invalid credential file")
  pure bytes

plan :: Config -> T.Text -> [T.Text] -> Int -> B.ByteString -> IO RolePlan
plan config@(Config profile _ _ _ _ _ _ _) role groups capacity password =
  require (mkRolePlan role capacity (connectRuntime config role groups password) (runtimeProbe profile role))

connectRuntime :: Config -> T.Text -> [T.Text] -> B.ByteString -> IO Connection
connectRuntime (Config profile _ host port _ _ _ _) role groups password =
  bracketOnError
    (connectPostgreSQL ("host=" <> BC.pack host <> " port=" <> BC.pack (show port) <> " dbname=" <> BC.pack (T.unpack (database profile)) <> " user=" <> BC.pack (T.unpack role) <> " connect_timeout=3 sslmode=disable password=" <> password))
    close
    $ \connection -> do
      valid <- runtimeProbe profile role connection
      memberships <- query_ connection "SELECT p.rolname::text, m.inherit_option AND NOT m.set_option AND NOT m.admin_option AND NOT p.rolcanlogin AND NOT (p.rolsuper OR p.rolcreaterole OR p.rolcreatedb OR p.rolreplication OR p.rolbypassrls) FROM pg_auth_members m JOIN pg_roles p ON p.oid=m.roleid WHERE m.member=(SELECT oid FROM pg_roles WHERE rolname=current_user)" :: IO [(T.Text, Bool)]
      unless (valid && sort memberships == sort [(group, True) | group <- groups]) (fail "unexpected runtime role or marker")
      pure connection

runtimeProbe :: Profile -> T.Text -> Connection -> IO Bool
runtimeProbe profile role connection = do
  rows <- query connection "SELECT current_database()::text, current_user::text, session_user::text, NOT (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls), current_setting('max_connections')::integer>=12, (SELECT array_agg(marker) FROM public.prod_stage_marker)=ARRAY[?]::text[] FROM pg_roles WHERE rolname=current_user" (Only (databaseMarker profile)) :: IO [(T.Text, T.Text, T.Text, Bool, Bool, Maybe Bool)]
  privileges <- query_ connection "SELECT has_function_privilege(current_user,'genesis.prod_context_token_valid(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_authenticate_session(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_issue_authentication_challenge(bytea,bytea,integer)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_issue_stepup_challenge(bytea,bytea,bytea,integer,text,bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_list_active_credentials(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_list_active_sessions(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_revoke_other_session(bytea,bytea,bytea,bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_charge_entry_rate(bytea,bytea,bytea,bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_rate_authenticated_owner(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_charge_preverify_rate(bytea,bytea)','EXECUTE')" :: IO [(Bool, Bool, Bool, Bool, Bool, Bool, Bool, Bool, Bool, Bool)]
  let expected = case role of
        "prod_stage_app" -> [(True, False, False, False, False, False, False, False, False, False)]
        "prod_stage_bearer" -> [(False, True, False, False, False, False, False, False, False, False)]
        "prod_stage_entry" -> [(False, False, True, True, True, True, True, True, True, True)]
        _ -> []
  pure (rows == [(database profile, role, role, True, True, Just True)] && privileges == expected)

awaitReady :: Int -> ReadinessMonitor -> IO ()
awaitReady remaining monitor = do
  snapshot <- readinessSnapshot monitor
  unless (readinessStatus snapshot == Ready) $
    if remaining <= 0
      then fail "production candidate database unavailable"
      else threadDelay 100000 >> awaitReady (remaining - 1) monitor

settings :: Int -> MVar (IO ()) -> IO Settings
settings port shutdown = do
  peers <- newMVar ([] :: [SockAddr])
  let admit peer = modifyMVar peers $ \active -> if length active < 16 then pure (peer : active, True) else pure (active, False)
      remove peer = modifyMVar_ peers (pure . delete peer)
  pure $
    setHost (fromString "127.0.0.1") $
      setPort port $
        setOnOpen admit $
          setOnClose remove $
            setTimeout 5 $
              setGracefulShutdownTimeout (Just 5) $
                setInstallShutdownHandler (putMVar shutdown) $
                  setOnException (\_ _ -> pure ()) defaultSettings
