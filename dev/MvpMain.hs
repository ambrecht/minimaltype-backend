{-# LANGUAGE OverloadedStrings #-}

-- Separately built local MVP service, deliberately not the ordinary backend.
-- No deployment config, mail provider, remote database or test auth bypass.
module Main (main) where

import Control.Concurrent.MVar
import Control.Exception (bracketOnError, onException)
import Control.Monad (unless)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.ByteString.Lazy as BL
import qualified Data.Text as T
import Database.PostgreSQL.Simple
import Infrastructure.DB.ConnectionSlot (withDatabaseSlot)
import Infrastructure.HTTP.PrivateAPI (privateApplication)
import Modules.Identity.Login (ChallengeDelivery, deliveryEmail, deliveryToken)
import Modules.Identity.Token (mkRateLimitSecret)
import Modules.Sync.Cursor (mkCursorSecret)
import Network.HTTP.Types (HeaderName, status403)
import Network.Socket (SockAddr)
import Network.Wai (Middleware, mapResponseHeaders, requestHeaders, responseLBS)
import Network.Wai.Handler.Warp
import System.Directory (canonicalizePath, removeFile, renameFile)
import System.Environment (getArgs)
import System.FilePath ((</>))
import System.IO (hClose, openBinaryTempFile)
import System.Posix.Signals (Handler (Catch), installHandler, sigINT, sigTERM)
import Text.Read (readMaybe)

main :: IO ()
main = do
  arguments <- getArgs
  (state, httpPort, databasePort) <- case arguments of
    [directory, http, database] -> do
      resolved <- canonicalizePath directory
      listenPort <- parsePort http
      storagePort <- parsePort database
      unless (listenPort /= storagePort) (fail "MVP ports must differ")
      pure (resolved, listenPort, storagePort)
    _ -> fail "usage: minimaltype-mvp-lab <owned state directory> <HTTP port> <database port>"
  marker <- B.readFile (state </> "marker")
  unless (marker == "MINIMALTYPE_MVP_LAB_ONLY\n") (fail "refusing non-MVP state")
  rateBytes <- B.readFile (state </> "rate.key")
  cursorBytes <- B.readFile (state </> "cursor.key")
  unless
    (B.length rateBytes == 32 && B.length cursorBytes == 32 && rateBytes /= cursorBytes)
    (fail "invalid separate MVP keys")
  rateKey <- maybe (fail "invalid rate key") pure (mkRateLimitSecret rateBytes)
  cursorKey <- maybe (fail "invalid cursor key") pure (mkCursorSecret cursorBytes)
  instanceId <- BC.takeWhile (/= '\n') <$> B.readFile (state </> "instance.id")
  unless (B.length instanceId == 64 && BC.all isHex instanceId) (fail "invalid MVP instance identity")
  settings <- localSettings httpPort
  withDatabaseSlot (connectMvp state databasePort "mvp_auth") $ \auth ->
    withDatabaseSlot (connectMvp state databasePort "mvp_app") $ \archive -> do
      application <- privateApplication "minimaltype-backend.invalid" auth archive rateKey cursorKey (deliverSyntheticMail state)
      putStrLn ("MVP backend listening on loopback 127.0.0.1:" <> show httpPort <> " (synthetic only)")
      runSettings settings (requireInstance instanceId application)

parsePort :: String -> IO Int
parsePort raw =
  case readMaybe raw of
    Just port | port >= 1024 && port <= 65535 -> pure port
    _ -> fail "invalid local MVP port"

isHex :: Char -> Bool
isHex char = (char >= 'a' && char <= 'f') || (char >= '0' && char <= '9')

instanceHeader :: HeaderName
instanceHeader = "X-MVP-Lab-Instance"

-- An instance discriminator, not account authentication. An accidentally
-- contacted lab must reject requests before any domain operation is reached.
requireInstance :: B.ByteString -> Middleware
requireInstance identity application request respond =
  case [value | (name, value) <- requestHeaders request, name == instanceHeader] of
    [supplied]
      | supplied == identity ->
          application request (respond . mapResponseHeaders ((instanceHeader, identity) :))
    _ ->
      respond (responseLBS status403 [("Content-Type", "application/json"), ("Cache-Control", "no-store")] "{\"error\":\"wrong_lab_instance\"}")

connectMvp :: FilePath -> Int -> String -> IO Connection
connectMvp state databasePort role = do
  rawPassword <- BC.readFile (state </> role <> ".password")
  let password = BC.takeWhile (/= '\n') rawPassword
  unless (B.length password == 64 && BC.all isHex password) (fail "invalid MVP role credential")
  bracketOnError
    ( connectPostgreSQL
        ( "host=127.0.0.1 port="
            <> BC.pack (show databasePort)
            <> " dbname=mt_genesis_mvp_lab user="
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
          "SELECT current_database(), current_user, marker, inet_server_addr()::text FROM public.mvp_marker" ::
          IO [(T.Text, T.Text, T.Text, T.Text)]
      unless
        ( rows == [("mt_genesis_mvp_lab", T.pack role, "MINIMALTYPE_MVP_LAB_ONLY", "127.0.0.1/32")]
            || rows == [("mt_genesis_mvp_lab", T.pack role, "MINIMALTYPE_MVP_LAB_ONLY", "127.0.0.1")]
        )
        (fail "refusing non-MVP database or nonloopback")
      pure connection

-- Never send a real email or log a login token. The local operator can
-- explicitly inspect the private synthetic mailbox. Every login still uses
-- the existing challenge and redemption service, no default account.
deliverSyntheticMail :: FilePath -> ChallengeDelivery -> IO ()
deliverSyntheticMail state delivery =
  case deliveryEmail delivery of
    "writer@mvp.invalid" -> writePrivateMail "writer"
    "second@mvp.invalid" -> writePrivateMail "second"
    _ -> pure ()
  where
    writePrivateMail name = do
      let mailbox = state </> "mailbox"
      bracketOnError (openBinaryTempFile mailbox "challenge.") cleanup $ \(temporary, handle) -> do
        BL.hPut
          handle
          ( JSON.encode
              ( JSON.object
                  ["email" JSON..= deliveryEmail delivery, "token" JSON..= deliveryToken delivery]
              )
          )
        hClose handle
        renameFile temporary (mailbox </> name <> ".json")
    cleanup (temporary, handle) = hClose handle `onException` removeFile temporary >> removeFile temporary

-- Same limits as the verified laboratory, with process-level SIGINT/SIGTERM
-- handling. No request path, header, credential or body logging.
localSettings :: Int -> IO Settings
localSettings port = do
  peers <- newMVar ([] :: [SockAddr])
  let admit peer = modifyMVar peers $ \active ->
        if length active < 16 then pure (peer : active, True) else pure (active, False)
      remove peer = modifyMVar_ peers (pure . filter (/= peer))
      install shutdown = do
        _ <- installHandler sigINT (Catch shutdown) Nothing
        _ <- installHandler sigTERM (Catch shutdown) Nothing
        pure ()
  pure $
    setHost "127.0.0.1" $
      setPort port $
        setOnOpen admit $
          setOnClose remove $
            setTimeout 5 $
              setGracefulShutdownTimeout (Just 5) $
                setInstallShutdownHandler install $
                  setOnException (\_ _ -> pure ()) defaultSettings
