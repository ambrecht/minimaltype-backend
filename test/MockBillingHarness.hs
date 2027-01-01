{-# LANGUAGE OverloadedStrings #-}

-- Disposable test executable, never imported by the production binary.
-- Independent mock HMAC authority; no Stripe/provider or payment support.
module Main (main) where

import Control.Exception (SomeException, bracketOnError, try)
import Control.Monad (unless)
import Core.Error (DomainError (InvalidJson))
import Crypto.Hash (Digest, SHA256, hash)
import Crypto.MAC.HMAC (HMAC, hmac)
import qualified Data.Aeson as JSON
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import Data.Bits ((.&.))
import qualified Data.ByteArray as BA
import Data.ByteArray.Encoding (Base (Base16), convertFromBase)
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.CaseInsensitive as CI
import Data.Int (Int64)
import Data.List (isPrefixOf)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime, defaultTimeLocale, formatTime, getCurrentTime, parseTimeM)
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import qualified Database.PostgreSQL.Simple.Transaction as Transaction
import Infrastructure.DB.ConnectionSlot
import Infrastructure.HTTP.Json (decodeStructuredJson)
import Infrastructure.HTTP.Transport
import Network.HTTP.Types
import Network.Wai
import Network.Wai.Handler.Warp
import System.Directory (canonicalizePath)
import System.Environment (getEnvironment, lookupEnv)
import System.FilePath ((</>))
import System.Posix.Files
import System.Posix.Signals (Handler (Catch), installHandler, sigTERM)
import System.Posix.User (getEffectiveUserID)
import Text.Read (readMaybe)

data Event = Event B.ByteString UUID Int64 T.Text T.Text (Maybe UTCTime)

main :: IO ()
main = do
  result <- try runHarness :: IO (Either SomeException ())
  either (const (fail "isolated mock billing unavailable")) pure result

required :: String -> IO String
required name = lookupEnv name >>= maybe (fail "missing mock fixture config") pure

parsePort :: String -> IO Int
parsePort raw = case readMaybe raw of
  Just port | port >= 1024 && port <= 65535 -> pure port
  _ -> fail "invalid fixture port"

lowerHex :: B.ByteString -> Bool
lowerHex raw = B.length raw == 64 && BC.all (\c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) raw

readPrivate :: FilePath -> IO B.ByteString
readPrivate path = do
  status <- getSymbolicLinkStatus path
  uid <- getEffectiveUserID
  unless (isRegularFile status && fileOwner status == uid && fileMode status .&. 0o777 == 0o600 && fileSize status <= 128) (fail "invalid private fixture file")
  raw <- B.readFile path
  pure (maybe raw id (B.stripSuffix "\n" raw))

runHarness :: IO ()
runHarness = do
  ambient <- getEnvironment
  unless (all (not . isPrefixOf "PG" . fst) ambient) (fail "ambient database config")
  enabled <- required "MT_MOCK_BILLING_ENABLE"
  directory <- required "MT_MOCK_BILLING_DIR"
  canonical <- canonicalizePath directory
  status <- getSymbolicLinkStatus directory
  uid <- getEffectiveUserID
  unless (enabled == "1" && directory == canonical && "/tmp/mt-production-candidate." `isPrefixOf` directory && isDirectory status && fileOwner status == uid && fileMode status .&. 0o777 == 0o700) (fail "invalid fixture")
  marker <- readPrivate (directory </> "marker")
  nonce <- readPrivate (directory </> "nonce")
  password <- readPrivate (directory </> "mock_billing.password")
  key <- readPrivate (directory </> "mock_billing.key")
  unless (marker == "MINIMALTYPE_PRODUCTION_STAGE_ONLY" && all lowerHex [nonce, password, key] && password /= key) (fail "invalid scoped fixture")
  dbPort <- parsePort =<< required "MT_MOCK_BILLING_DB_PORT"
  httpPort <- parsePort =<< required "MT_MOCK_BILLING_HTTP_PORT"
  unless (dbPort /= httpPort) (fail "invalid fixture port collision")
  withDatabaseSlot (connectFixture dbPort nonce password) $ \slot -> do
    ready <- tryUseConnection slot (const (pure True))
    unless (ready == Just True) (fail "mock billing storage unavailable")
    admission <- newAdmission 1
    let install shutdown = do
          _ <- installHandler sigTERM (Catch shutdown) Nothing
          pure ()
        settings = setInstallShutdownHandler install $ setHost "127.0.0.1" $ setPort httpPort $ setTimeout 5 defaultSettings
    runSettings settings (withResponseAdmission admission (billingApplication key slot))

connectFixture :: Int -> B.ByteString -> B.ByteString -> IO Connection
connectFixture port nonce password =
  bracketOnError
    (connectPostgreSQL ("host=127.0.0.1 port=" <> BC.pack (show port) <> " dbname=mt_genesis_production_stage user=prod_stage_mock_billing connect_timeout=3 sslmode=disable password=" <> password))
    close
    $ \connection -> do
      identity <- query_ connection "SELECT current_database()::text,current_user::text,session_user::text,(SELECT marker||':'||nonce FROM public.prod_stage_marker),NOT(rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls) FROM pg_roles WHERE rolname=current_user" :: IO [(T.Text, T.Text, T.Text, T.Text, Bool)]
      membership <- query_ connection "SELECT p.rolname::text,m.inherit_option AND NOT m.set_option AND NOT m.admin_option AND NOT p.rolcanlogin AND NOT(p.rolsuper OR p.rolcreaterole OR p.rolcreatedb OR p.rolreplication OR p.rolbypassrls) FROM pg_auth_members m JOIN pg_roles p ON p.oid=m.roleid WHERE m.member=(SELECT oid FROM pg_roles WHERE rolname=current_user)" :: IO [(T.Text, Bool)]
      acl <- query_ connection "SELECT has_function_privilege(current_user,'genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz)','EXECUTE'),has_any_column_privilege(current_user,'genesis.entitlements','SELECT,INSERT,UPDATE,REFERENCES'),has_any_column_privilege(current_user,'genesis.originals','SELECT,INSERT,UPDATE,REFERENCES'),has_any_column_privilege(current_user,'genesis.auth_sessions','SELECT,INSERT,UPDATE,REFERENCES'),has_table_privilege(current_user,'genesis.prod_mock_billing_customers','SELECT,INSERT,UPDATE,DELETE'),has_table_privilege(current_user,'genesis.prod_mock_billing_events','SELECT,INSERT,UPDATE,DELETE')" :: IO [(Bool, Bool, Bool, Bool, Bool, Bool)]
      unless (identity == [("mt_genesis_production_stage", "prod_stage_mock_billing", "prod_stage_mock_billing", "MINIMALTYPE_PRODUCTION_STAGE_ONLY:" <> TE.decodeUtf8 nonce, True)] && membership == [("genesis_prod_mock_billing_api", True)] && acl == [(True, False, False, False, False, False)]) (fail "wrong isolated billing identity")
      pure connection

freshTimestamp :: B.ByteString -> IO Bool
freshTimestamp raw = do
  now <- floor . utcTimeToPOSIXSeconds <$> getCurrentTime
  pure $ case readMaybe (BC.unpack raw) :: Maybe Integer of
    Just timestamp -> BC.pack (show timestamp) == raw && abs (now - timestamp) <= 300
    _ -> False

verifySignature :: B.ByteString -> B.ByteString -> B.ByteString -> B.ByteString -> Bool
verifySignature key timestamp body signature
  | not (lowerHex signature) = False
  | otherwise = case convertFromBase Base16 signature :: Either String B.ByteString of
      Left _ -> False
      Right supplied ->
        let expected = BA.convert (hmac key ("minimaltype.mock.billing.v1\0" <> timestamp <> "\0" <> body) :: HMAC SHA256) :: B.ByteString
         in BA.constEq expected supplied

billingApplication :: B.ByteString -> DatabaseSlot -> Application
billingApplication key slot request respond = withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | not (isPrivateLoopbackRequest "minimaltype-mock-billing.invalid" request) || any forbidden (requestHeaders request) = pure (denied requestId)
      | rawPathInfo request /= "/internal/test/mock-billing/event" = pure (failureResponse requestId status404 "not_found" False)
      | requestMethod request /= methodPost = pure (methodNotAllowed "POST" requestId)
      | not (B.null (rawQueryString request)) || headerValues hContentType request /= ["application/json"] || not framing = pure (invalidRequest requestId)
      | otherwise = case (headerValues "X-Mock-Billing-Timestamp" request, headerValues "X-Mock-Billing-Signature" request) of
          ([timestamp], [signature]) -> do
            fresh <- freshTimestamp timestamp
            if not fresh || not (lowerHex signature)
              then pure (denied requestId)
              else do
                body <- readBoundedBody 8192 request
                case body of
                  Left failure -> pure (bodyFailureResponse requestId failure)
                  Right bytes
                    | not (verifySignature key timestamp bytes signature) -> pure (denied requestId)
                    | otherwise -> case decodeStructuredJson bytes >>= either (const (Left InvalidJson)) Right . parseEither parseEvent of
                        Left _ -> pure (invalidRequest requestId)
                        Right event -> do
                          applied <- tryUseConnection slot $ \connection -> do
                            stillFresh <- freshTimestamp timestamp
                            if not stillFresh then pure (denied requestId) else applyEvent connection requestId bytes event
                          pure (maybe (temporaryFailure requestId) id applied)
          _ -> pure (denied requestId)
    denied requestId = failureResponse requestId status403 "forbidden" False
    forbidden (name, _) = let folded = CI.foldedCase name in any (`B.isPrefixOf` folded) ["x-forwarded-", "sec-fetch-", "x-minimaltype-"] || folded `elem` ["authorization", "referer", "x-real-ip", "cookie", "origin", "forwarded"]
    framing = case (headerValues hContentLength request, headerValues "Transfer-Encoding" request) of
      ([_], []) -> True
      ([], ["chunked"]) -> True
      _ -> False

parseEvent :: JSON.Value -> Parser Event
parseEvent = JSON.withObject "MockBillingEvent" $ \fields -> do
  unless (KM.size fields == 6 && all (`KM.member` fields) ["eventId", "customerId", "version", "source", "state", "validUntil"]) (fail "unexpected fields")
  rawEvent <- fields JSON..: "eventId"
  event <- case UUID.fromText rawEvent of
    Just value | UUID.toText value == rawEvent -> pure value
    _ -> fail "invalid event"
  rawCustomer <- TE.encodeUtf8 <$> fields JSON..: "customerId"
  customer <- if lowerHex rawCustomer then either (const (fail "invalid customer")) pure (convertFromBase Base16 rawCustomer) else fail "invalid customer"
  version <- fields JSON..: "version"
  source <- fields JSON..: "source"
  state <- fields JSON..: "state"
  rawDeadline <- fields JSON..: "validUntil"
  deadline <- traverse parseDeadline rawDeadline
  unless (version >= 1 && version <= 1000000000 && source `elem` ["webhook", "reconcile"] && ((state == "grant" && deadline /= Nothing) || (state == "revoke" && deadline == Nothing))) (fail "invalid event state")
  pure (Event customer event version source state deadline)
  where
    parseDeadline candidate =
      case parseTimeM True defaultTimeLocale "%Y-%m-%dT%H:%M:%SZ" candidate of
        Just result | formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%SZ" (result :: UTCTime) == candidate -> pure result
        _ -> fail "invalid date"

applyEvent :: Connection -> T.Text -> B.ByteString -> Event -> IO Response
applyEvent connection requestId bytes (Event customer event version source state deadline) =
  Transaction.withTransactionMode (Transaction.TransactionMode Transaction.ReadCommitted Transaction.ReadWrite) connection $ do
    let digest = BA.convert (hash bytes :: Digest SHA256) :: B.ByteString
    rows <- query connection "SELECT genesis.prod_apply_mock_billing(?,?,?,?,?,?,?)" (Binary customer, event, version, Binary digest, source, state, deadline) :: IO [Only (Maybe T.Text)]
    pure $ case rows of
      [Only (Just outcome)] | outcome `elem` ["applied", "ignored", "replayed"] -> jsonResponse status200 (JSON.object ["result" JSON..= outcome])
      [Only Nothing] -> failureResponse requestId status403 "forbidden" False
      _ -> temporaryFailure requestId
