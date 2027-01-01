{-# LANGUAGE OverloadedStrings #-}

-- Shared guarded disposable synthetic PostgreSQL test harness.
module ProductionLabHarness
  ( request,
    expectContext,
    expectRight,
    checkMarker,
    openRole,
    withRole,
    withSyntheticAdmin,
    expectSqlState,
    gucCleared,
  )
where

import Control.Exception (bracket, bracketOnError, try)
import Control.Monad (unless, void)
import Core.Types
import qualified Data.ByteString.Char8 as BC
import Data.Char (isAlphaNum, isAscii)
import Data.Maybe (fromJust)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Data.Time.Format (defaultTimeLocale, parseTimeOrError)
import Database.PostgreSQL.Simple
import Modules.Identity.Context
import Modules.Writing.Domain
import System.Environment (getEnv)
import Test.Hspec
import Text.Printf (printf)

request :: Int -> Int -> T.Text -> ArchiveRequest
request sid op original =
  ArchiveRequest
    (fromJust (mkSessionId (T.pack (printf "00000000-0000-4000-8000-%012d" sid))))
    (fromJust (mkOperationId (T.pack (printf "11111111-1111-4111-8111-%012d" op))))
    (either (error . show) id (mkOriginal original))
    Nothing
    instant
  where
    instant :: UTCTime
    instant = parseTimeOrError True defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ" "2026-12-29T13:24:00Z"

expectContext :: Maybe AccountContext -> IO AccountContext
expectContext Nothing = expectationFailure "expected isolated verified context" >> fail "context absent"
expectContext (Just verifiedContext) = pure verifiedContext

expectRight :: (Show e) => Either e a -> IO a
expectRight (Left err) = expectationFailure (show err) >> fail "unexpected domain rejection"
expectRight (Right value) = pure value

checkMarker :: T.Text -> Connection -> IO ()
checkMarker expectedRole connection = do
  marker <- query_ connection "SELECT current_database(),current_user,host(inet_server_addr()),marker FROM public.prod_context_lab_marker" :: IO [(T.Text, T.Text, T.Text, T.Text)]
  unless (marker == [("mt_genesis_lab", expectedRole, "127.0.0.1", "GENESIS_SYNTHETIC_TYPED_CONTEXT_ONLY")]) $
    fail "not disposable restricted typed-context lab"

openRole :: T.Text -> IO Connection
openRole role = do
  unless (role `elem` ["mt_context_prod_bearer", "mt_context_prod_app", "mt_context_alpha_auth", "mt_context_prod_entry", "mt_app", "mt_auth"]) $
    fail "unexpected synthetic role"
  bracketOnError
    (connectPostgreSQL ("host=127.0.0.1 port=58717 dbname=mt_genesis_lab sslmode=disable connect_timeout=3 user=" <> TE.encodeUtf8 role))
    close
    $ \connection -> checkMarker role connection >> pure connection

withRole :: T.Text -> (Connection -> IO a) -> IO a
withRole role = bracket (openRole role) close

-- Privileged fixture state transitions only after the actual guarded
-- disposable database/role marker; never read DATABASE_URL or real credentials.
withSyntheticAdmin :: (Connection -> IO a) -> IO a
withSyntheticAdmin action = do
  login <- getEnv "MT_CONTEXT_LAB_ADMIN"
  unless (not (null login) && all (\ch -> isAscii ch && (isAlphaNum ch || ch `elem` ("_-" :: String))) login) $
    fail "invalid disposable administrator login"
  bracket
    (connectPostgreSQL ("host=127.0.0.1 port=58717 dbname=mt_genesis_lab sslmode=disable connect_timeout=3 user=" <> BC.pack login))
    close
    $ \connection -> checkMarker (T.pack login) connection >> action connection

expectSqlState :: BC.ByteString -> IO a -> IO ()
expectSqlState expected action = do
  result <- try (void action) :: IO (Either SqlError ())
  case result of
    Left denied -> sqlState denied `shouldBe` expected
    Right _ -> expectationFailure "unexpected successful restricted operation"

gucCleared :: Connection -> Expectation
gucCleared connection =
  (query_ connection "SELECT nullif(current_setting('app.owner_id',true),'') IS NULL" :: IO [Only Bool])
    `shouldReturn` [Only True]
