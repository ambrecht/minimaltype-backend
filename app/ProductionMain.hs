{-# LANGUAGE OverloadedStrings #-}

-- Explicit isolated production candidate. No Alpha/lab fallback, migration
-- runner, public listener or user provisioning authority.
module Main (main) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, race, wait, waitEither, withAsync)
import Control.Concurrent.MVar
import Control.Exception (Handler (..), SomeException, bracketOnError, catches, try)
import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import Data.List (delete, isPrefixOf, nub, sort)
import Data.String (fromString)
import qualified Data.Text as T
import Data.Time (getCurrentTime)
import Database.PostgreSQL.Simple
import Infrastructure.DB.RoleComposition
import Infrastructure.DB.RolePool (PoolInvariant, PoolResult (..), RolePool, mkPoolCapacity, tryPoolUse, withRolePool)
import Infrastructure.HTTP.ProductionArchiveKey
import Infrastructure.HTTP.ProductionArchiveTransport
import Infrastructure.HTTP.ProductionEntryKey
import Infrastructure.HTTP.ProductionEntryTransport
import Infrastructure.HTTP.ProductionObservability
import Modules.Identity.ProductionEntry (mkEntryRateKey)
import Modules.Search.PostgreSQL (ProjectionResult (..), projectNextProduction)
import Modules.Sync.Cursor (mkCursorSecret)
import Network.Socket (SockAddr)
import Network.Wai (Application)
import Network.Wai.Handler.Warp
import System.Environment (getEnvironment, lookupEnv)
import System.FilePath ((</>))
import System.Posix.Signals (Handler (Catch), installHandler, sigINT, sigTERM)
import Text.Read (readMaybe)

data Config = Config FilePath String Int Int Int B.ByteString B.ByteString

database :: T.Text
database = "mt_genesis_production_stage"

main :: IO ()
main = do
  result <- try runCandidate :: IO (Either SomeException ())
  either (const (fail "production candidate stopped or unavailable")) pure result

runCandidate :: IO ()
runCandidate = do
  config@(Config _ _ _ entryPort archivePort entryId archiveId) <- loadConfig
  entryKey <- readSecret config "prod_entry.key"
  archiveKey <- readSecret config "prod_archive.key"
  cursorBytes <- readSecret config "prod_cursor.key"
  rateBytes <- readSecret config "prod_rate.key"
  appPassword <- readSecret config "prod_app.password"
  bearerPassword <- readSecret config "prod_bearer.password"
  entryPassword <- readSecret config "prod_entry.password"
  searchPassword <- readSecret config "prod_search.password"
  unless (length (nub [entryKey, archiveKey, cursorBytes, rateBytes, appPassword, bearerPassword, entryPassword, searchPassword]) == 8 && entryId /= archiveId) (fail "separate credentials required")
  activeEntry <- require (mkEntryServiceKey entryId entryKey)
  now <- getCurrentTime
  ring <- require (mkEntryKeyRing now activeEntry Nothing)
  archive <- require (mkArchiveServiceKey archiveId archiveKey)
  cursor <- require (mkCursorSecret cursorBytes)
  rate <- require (mkEntryRateKey rateBytes)
  archivePlan <- plan config "prod_stage_app" ["genesis_app", "genesis_prod_context_api"] 2 appPassword
  bearerPlan <- plan config "prod_stage_bearer" ["genesis_prod_bearer_api"] 1 bearerPassword
  entryPlan <- plan config "prod_stage_entry" ["genesis_prod_entry_api", "genesis_prod_lifecycle_api"] 1 entryPassword
  -- Three-role composition: 4 work+3 readiness; reserve includes one and
  -- only one dedicated worker work handle plus two operational handles.
  composition <- require (mkPoolComposition 12 3 database archivePlan bearerPlan entryPlan)
  searchCapacity <- require (mkPoolCapacity 1)
  policy <- require (mkReadinessPolicy 250 1500)
  limits <- require (mkArchiveLimits 3700000 3800000)
  liveFlag <- lookupEnv "MT_PROD_STAGE_LIVE_TEST_ENABLE"
  liveEnabled <- require $ case liveFlag of
    Nothing -> Just False
    Just "1" -> Just True
    _ -> Nothing
  withRolePool searchCapacity database "prod_stage_search" (connectStage config "prod_stage_search" ["genesis_prod_search_worker"] searchPassword) $ \searchPool ->
    withRoleComposition composition $ \pools -> withReadinessMonitor policy pools $ \monitor -> do
      awaitReady 100 monitor
      (entryApp, entryAdmission) <- productionEntryApplicationObserved rate ring pools
      (archiveApp, archiveAdmission) <- productionArchiveApplicationObservedWithPrivateLive liveEnabled archive limits pools monitor cursor
      entryMetrics <- newRequestMetrics
      archiveMetrics <- newRequestMetrics
      interval <- metricsInterval
      withAsync (searchLoop searchPool) $ \worker -> do
        link worker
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
  enabled <- required "MT_PROD_STAGE_ENABLE"
  directory <- required "MT_PROD_STAGE_SECRET_DIR"
  host <- required "MT_PROD_STAGE_DB_HOST"
  dbPort <- parsePort =<< required "MT_PROD_STAGE_DB_PORT"
  entryPort <- parsePort =<< required "MT_PROD_STAGE_ENTRY_PORT"
  archivePort <- parsePort =<< required "MT_PROD_STAGE_ARCHIVE_PORT"
  entryId <- BC.pack <$> required "MT_PROD_STAGE_ENTRY_KEY_ID"
  archiveId <- BC.pack <$> required "MT_PROD_STAGE_ARCHIVE_KEY_ID"
  unless (enabled == "1" && host `elem` ["db", "127.0.0.1"] && length (nub [dbPort, entryPort, archivePort]) == 3 && not (null directory)) (fail "invalid stage configuration")
  pure (Config directory host dbPort entryPort archivePort entryId archiveId)

parsePort :: String -> IO Int
parsePort raw = require $ case readMaybe raw of
  Just port | port >= 1024 && port <= 65535 -> Just port
  _ -> Nothing

readSecret :: Config -> FilePath -> IO B.ByteString
readSecret (Config directory _ _ _ _ _ _) name = do
  raw <- B.readFile (directory </> name)
  let bytes = maybe raw id (B.stripSuffix "\n" raw)
      hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
  unless (B.length bytes == 64 && BC.all hex bytes) (fail "invalid credential file")
  pure bytes

plan :: Config -> T.Text -> [T.Text] -> Int -> B.ByteString -> IO RolePlan
plan config role groups capacity password = require (mkRolePlan role capacity (connectStage config role groups password) (stageProbe role))

connectStage :: Config -> T.Text -> [T.Text] -> B.ByteString -> IO Connection
connectStage (Config _ host port _ _ _ _) role groups password =
  bracketOnError
    (connectPostgreSQL ("host=" <> BC.pack host <> " port=" <> BC.pack (show port) <> " dbname=mt_genesis_production_stage user=" <> BC.pack (T.unpack role) <> " connect_timeout=3 sslmode=disable password=" <> password))
    close
    $ \connection -> do
      valid <- stageProbe role connection
      memberships <- query_ connection "SELECT p.rolname::text, m.inherit_option AND NOT m.set_option AND NOT m.admin_option AND NOT p.rolcanlogin AND NOT (p.rolsuper OR p.rolcreaterole OR p.rolcreatedb OR p.rolreplication OR p.rolbypassrls) FROM pg_auth_members m JOIN pg_roles p ON p.oid=m.roleid WHERE m.member=(SELECT oid FROM pg_roles WHERE rolname=current_user)" :: IO [(T.Text, Bool)]
      unless (valid && sort memberships == sort [(group, True) | group <- groups]) (fail "unexpected stage role or marker")
      pure connection

stageProbe :: T.Text -> Connection -> IO Bool
stageProbe role connection = do
  rows <- query_ connection "SELECT current_database()::text, current_user::text, session_user::text, NOT (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls), current_setting('max_connections')::integer>=12, (SELECT array_agg(marker) FROM public.prod_stage_marker)=ARRAY['MINIMALTYPE_PRODUCTION_STAGE_ONLY']::text[] FROM pg_roles WHERE rolname=current_user" :: IO [(T.Text, T.Text, T.Text, Bool, Bool, Maybe Bool)]
  privileges <- query_ connection "SELECT has_function_privilege(current_user,'genesis.prod_context_token_valid(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_authenticate_session(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_issue_authentication_challenge(bytea,bytea,integer)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_issue_stepup_challenge(bytea,bytea,bytea,integer,text,bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_list_active_credentials(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_list_active_sessions(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_revoke_other_session(bytea,bytea,bytea,bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_charge_entry_rate(bytea,bytea,bytea,bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_rate_authenticated_owner(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_charge_preverify_rate(bytea,bytea)','EXECUTE')" :: IO [(Bool, Bool, Bool, Bool, Bool, Bool, Bool, Bool, Bool, Bool)]
  closurePrivileges <- query_ connection "SELECT has_function_privilege(current_user,'genesis.prod_closure_status(bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_submit_closure_request(bytea,bytea,bytea)','EXECUTE'),has_function_privilege(current_user,'genesis.prod_cancel_closure_request(bytea,bytea,bytea)','EXECUTE')" :: IO [(Bool, Bool, Bool)]
  searchPrivileges <- query_ connection "SELECT has_function_privilege(current_user,'genesis.prod_next_search_owner()','EXECUTE'),has_function_privilege(current_user,'genesis.prod_lock_search_owner()','EXECUTE')" :: IO [(Bool, Bool)]
  livePrivileges <- query_ connection "SELECT has_table_privilege(current_user,'genesis.prod_live_segments','SELECT'),has_table_privilege(current_user,'genesis.prod_live_segments','INSERT'),has_table_privilege(current_user,'genesis.prod_live_receipts','SELECT'),has_table_privilege(current_user,'genesis.prod_live_receipts','INSERT'),has_table_privilege(current_user,'genesis.prod_live_segments','UPDATE,DELETE'),has_table_privilege(current_user,'genesis.prod_live_receipts','UPDATE,DELETE')" :: IO [(Bool, Bool, Bool, Bool, Bool, Bool)]
  let liveExpected = if role == "prod_stage_app" then [(True, True, True, True, False, False)] else [(False, False, False, False, False, False)]
      searchExpected = if role == "prod_stage_search" then [(True, True)] else [(False, False)]
      closureExpected = if role == "prod_stage_entry" then [(True, True, True)] else [(False, False, False)]
      expected = case role of
        "prod_stage_app" -> [(True, False, False, False, False, False, False, False, False, False)]
        "prod_stage_bearer" -> [(False, True, False, False, False, False, False, False, False, False)]
        "prod_stage_entry" -> [(False, False, True, True, True, True, True, True, True, True)]
        "prod_stage_search" -> [(False, False, False, False, False, False, False, False, False, False)]
        _ -> []
  pure (rows == [(database, role, role, True, True, Just True)] && privileges == expected && closurePrivileges == closureExpected && searchPrivileges == searchExpected && livePrivileges == liveExpected)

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

-- Single supervised loop: no fanout, raw text, query, owner or SQL log.
-- Storage failure discards the lease and delays; async cancellation is not
-- swallowed. Projection retry classification remains durable in the job.
searchLoop :: RolePool -> IO ()
searchLoop pool = do
  result <-
    tryPoolUse pool projectNextProduction
      `catches` [ Handler (unavailable :: SqlError -> IO (PoolResult ProjectionResult)),
                  Handler (unavailable :: IOError -> IO (PoolResult ProjectionResult)),
                  Handler (unavailable :: PoolInvariant -> IO (PoolResult ProjectionResult))
                ]
  threadDelay (case result of PoolUsed Indexed -> 250000; PoolUsed _ -> 500000; _ -> 2000000)
  searchLoop pool
  where
    unavailable _ = pure PoolUnavailable
