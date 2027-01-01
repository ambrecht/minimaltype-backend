{-# LANGUAGE OverloadedStrings #-}

-- Only isolated synthetic test roles and fixed loopback endpoint. No HTTP,
-- production login, privileged runtime membership or real manuscript access.
module Main (main) where

import Control.Exception (bracket, try)
import Control.Monad (unless, void)
import Core.Error
import Core.Types
import qualified Data.ByteString.Char8 as BC
import Data.Char (isAlphaNum, isAscii)
import Data.Int (Int64)
import Data.Maybe (fromJust, isNothing)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Data.Time.Format (defaultTimeLocale, parseTimeOrError)
import Database.PostgreSQL.Simple
import Infrastructure.DB.Archive
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (ReadOwnArchive))
import Modules.Identity.Context
import Modules.Writing.Domain
import System.Environment (getEnv)
import Test.Hspec
import Text.Printf (printf)

ownerP, ownerQ, ownerAlpha :: AccountId
ownerP = fromJust (mkAccountId "00000000-0000-4000-8000-000000001901")
ownerQ = fromJust (mkAccountId "00000000-0000-4000-8000-000000001902")
ownerAlpha = fromJust (mkAccountId "00000000-0000-4000-8000-000000001903")

token :: T.Text -> T.Text
token = T.replicate 64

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

withRole :: T.Text -> (Connection -> IO a) -> IO a
withRole role action = do
  unless (role `elem` ["mt_context_prod_bearer", "mt_context_prod_app", "mt_context_alpha_auth", "mt_app", "mt_auth"]) $
    fail "unexpected synthetic role"
  bracket
    (connectPostgreSQL ("host=127.0.0.1 port=58717 dbname=mt_genesis_lab sslmode=disable connect_timeout=3 user=" <> TE.encodeUtf8 role))
    close
    $ \connection -> checkMarker role connection >> action connection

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

main :: IO ()
main = hspec $ describe "isolated typed namespace and owner transaction capabilities" $ do
  it "uses exact proved lanes, protects archive writes, revalidates on reuse and preserves legacy compatibility" $
    withRole "mt_context_prod_bearer" $ \bearer ->
      withRole "mt_context_prod_app" $ \app ->
        withRole "mt_context_alpha_auth" $ \alphaAuth ->
          withRole "mt_auth" $ \ordinaryAuth ->
            withRole "mt_app" $ \legacyApp ->
              withSyntheticAdmin $ \admin -> do
                p <- authenticateProduction bearer (token "P") >>= expectContext
                q <- authenticateProduction bearer (token "Q") >>= expectContext
                r <- authenticateProduction bearer (token "R") >>= expectContext
                alpha <- authenticateHosted alphaAuth (token "H") >>= expectContext
                ordinary <- authenticate ordinaryAuth (token "O") >>= expectContext
                legacyAlpha <- authenticate ordinaryAuth (token "H") >>= expectContext
                accountId p `shouldBe` ownerP
                accountId q `shouldBe` ownerQ
                accountId r `shouldBe` ownerP
                accountId alpha `shouldBe` ownerAlpha
                accountId legacyAlpha `shouldBe` ownerAlpha
                accountId ordinary `shouldBe` ownerP
                mapM_ (\value -> authenticateProduction bearer value >>= (\result -> isNothing result `shouldBe` True)) [token "O", token "H", token "X", "malformed"]
                mapM_ (\value -> authenticateHosted alphaAuth value >>= (\result -> isNothing result `shouldBe` True)) [token "O", token "P", token "X"]
                mapM_ (\value -> authenticate ordinaryAuth value >>= (\result -> isNothing result `shouldBe` True)) [token "P", token "Q", token "X"]
                revokeProductionContext bearer ordinary `shouldReturn` False
                revokeProductionContext bearer alpha `shouldReturn` False
                -- Narrow bearer: no manuscript, verifier or context authority.
                expectSqlState "42501" (query_ bearer "SELECT original_utf8 FROM genesis.originals LIMIT 0" :: IO [Only BC.ByteString])
                expectSqlState "42501" (query_ bearer "SELECT token_hash FROM genesis.auth_sessions LIMIT 0" :: IO [Only BC.ByteString])
                expectSqlState "42501" (query_ bearer "SELECT genesis.prod_issue_authentication_challenge(NULL,NULL,1)" :: IO [Only Bool])
                expectSqlState "42501" (query_ bearer "SELECT genesis.prod_context_token_valid(NULL)" :: IO [Only Bool])
                -- App can revalidate, but cannot look up/mint/revoke bearer or
                -- inherit the ordinary app's destructive synthetic reset helper.
                expectSqlState "42501" (query_ app "SELECT account_id FROM genesis.prod_authenticate_session(NULL)" :: IO [Only T.Text])
                expectSqlState "42501" (query_ app "SELECT genesis.prod_revoke_session(NULL,NULL)" :: IO [Only Bool])
                expectSqlState "42501" (query_ app "SELECT public.lab_reset()::text" :: IO [Only T.Text])
                -- Explicit RC on the actual owner transaction even when the
                -- connection's default would otherwise retain an old snapshot.
                _ <- execute_ app "SET default_transaction_isolation='repeatable read'"
                withAuthorizedAccount app p ownerP ReadOwnArchive SharedRead $ \connection _ _ ->
                  (query_ connection "SHOW transaction_isolation" :: IO [Only T.Text]) `shouldReturn` [Only "read committed"]
                _ <- execute_ app "RESET default_transaction_isolation"
                gucCleared app

                let pRequest = request 19010 19010 "Production synthetic P — exact \r\n文字"
                    qRequest = request 19010 19010 "Production synthetic Q independent"
                    denied = request 19011 19011 "must not commit"
                    failed = request 19012 999 "synthetic receipt rollback"
                    qSecond = request 19013 19013 "next owner connection reuse"
                pFirst <- archiveSession app p ownerP pRequest >>= expectRight
                pReplay <- archiveSession app p ownerP pRequest >>= expectRight
                createdNew pFirst `shouldBe` True
                createdNew pReplay `shouldBe` False
                archiveReceipt pFirst `shouldBe` archiveReceipt pReplay
                loadOriginal app p ownerP (arSession pRequest) `shouldReturn` Right (Just (TE.encodeUtf8 "Production synthetic P — exact \r\n文字"))
                archiveSession app p ownerQ denied `shouldReturn` Left WrongAccount
                loadOriginal app q ownerQ (arSession pRequest) `shouldReturn` Right Nothing
                _ <- archiveSession app q ownerQ qRequest >>= expectRight
                loadOriginal app q ownerQ (arSession qRequest) `shouldReturn` Right (Just (TE.encodeUtf8 "Production synthetic Q independent"))
                gucCleared app

                -- Exact production checker is unavailable on the historical
                -- app role: SQL failure, not generic fallback or partial write.
                expectSqlState "42501" (archiveSession legacyApp p ownerP denied)
                gucCleared legacyApp
                loadOriginal app p ownerP (arSession denied) `shouldReturn` Right Nothing

                -- Existing guarded receipt trigger injects an actual failure
                -- after original work begins. Rollback and same connection
                -- reuse for another production owner must remain safe.
                expectSqlState "P0001" (archiveSession app p ownerP failed)
                gucCleared app
                loadOriginal app p ownerP (arSession failed) `shouldReturn` Right Nothing
                _ <- archiveSession app q ownerQ qSecond >>= expectRight
                gucCleared app

                -- Exact typed Alpha context requires its marker on every
                -- transaction; ordinary compatibility is still intentional.
                let aRequest = request 19014 19014 "Alpha synthetic original"
                _ <- archiveSession legacyApp alpha ownerAlpha aRequest >>= expectRight
                -- Guarded synthetic operator marker removal (not a runtime
                -- revocation endpoint), still ordered by the owner lock.
                withTransaction admin $ do
                  _ <- query admin "SELECT owner_id::text FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only (accountUUID ownerAlpha)) :: IO [Only T.Text]
                  _ <- execute_ admin "DELETE FROM genesis.alpha_session_grants WHERE token_hash=sha256(convert_to(repeat('H',64),'UTF8'))"
                  pure ()
                loadOriginal legacyApp alpha ownerAlpha (arSession aRequest) `shouldReturn` Left InvalidCredential
                loadOriginal legacyApp legacyAlpha ownerAlpha (arSession aRequest) `shouldReturn` Right (Just (TE.encodeUtf8 "Alpha synthetic original"))
                gucCleared legacyApp

                -- Exact targeted production revoke uses opaque context only;
                -- another token for the same owner remains live.
                revokeProductionContext bearer r `shouldReturn` True
                revokeProductionContext bearer r `shouldReturn` False
                loadOriginal app r ownerP (arSession pRequest) `shouldReturn` Left InvalidCredential
                loadOriginal app p ownerP (arSession pRequest) `shouldReturn` Right (Just (TE.encodeUtf8 "Production synthetic P — exact \r\n文字"))
                gucCleared app

                -- Guarded synthetic operator state updates after acquisition
                -- of opaque capability. Same owner lock ordering as service.
                withTransaction admin $ do
                  _ <- query admin "SELECT owner_id::text FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only (accountUUID ownerP)) :: IO [Only T.Text]
                  _ <- execute_ admin "UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE credential_id=decode('1901','hex')"
                  pure ()
                archiveSession app p ownerP denied `shouldReturn` Left InvalidCredential
                _ <- authenticateProduction bearer (token "P") >>= (\result -> isNothing result `shouldBe` True)
                gucCleared app
                loadOriginal app q ownerQ (arSession qSecond) `shouldReturn` Right (Just (TE.encodeUtf8 "next owner connection reuse"))
                withTransaction admin $ do
                  _ <- query admin "SELECT owner_id::text FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only (accountUUID ownerQ)) :: IO [Only T.Text]
                  _ <- execute admin "UPDATE genesis.accounts SET state='deleting' WHERE owner_id=?" (Only (accountUUID ownerQ))
                  pure ()
                archiveSession app q ownerQ denied `shouldReturn` Left AccountUnavailable
                gucCleared app

                -- Independent original/receipt/change counts show rejection
                -- and injected rollback did not leak a row or sequence.
                counts <- query admin "SELECT owner_id::text,sync_seq,(SELECT count(*) FROM genesis.originals o WHERE o.owner_id=a.owner_id),(SELECT count(*) FROM genesis.operation_receipts r WHERE r.owner_id=a.owner_id),(SELECT count(*) FROM genesis.changes c WHERE c.owner_id=a.owner_id) FROM genesis.accounts a WHERE owner_id IN (?,?) ORDER BY owner_id" (accountUUID ownerP, accountUUID ownerQ) :: IO [(T.Text, Int64, Int64, Int64, Int64)]
                counts `shouldBe` [("00000000-0000-4000-8000-000000001901", 1, 1, 1, 1), ("00000000-0000-4000-8000-000000001902", 2, 2, 2, 2)]
