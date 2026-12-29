{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Concurrent (newEmptyMVar, putMVar, takeMVar)
import Control.Concurrent.Async (async, mapConcurrently, wait, withAsync)
import Control.Exception (bracket, try)
import Control.Monad (forM_, replicateM)
import Core.Error
import Core.Types
import Data.Aeson (eitherDecodeStrict')
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import Data.Char (ord)
import Data.Int (Int64)
import Data.Maybe (fromJust)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Data.Time.Format (defaultTimeLocale, parseTimeOrError)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Infrastructure.DB.Archive
import Infrastructure.HTTP.Json
import qualified Modules.Entitlements.Policy as E
import Modules.Identity.Context
import Modules.Identity.Login
import Modules.Identity.Token (RateLimitSecret, fingerprintPresentedToken, mkRateLimitSecret)
import Modules.Search.PostgreSQL
import Modules.Sync.Cursor (mkCursorSecret)
import Modules.Sync.Domain
import Modules.Sync.PostgreSQL (pullChangesPage)
import Modules.Sync.Snapshot (SnapshotPage (..))
import Modules.Sync.SnapshotPostgreSQL (recoverSnapshotPage)
import Modules.Writing.Contract.V1
import Modules.Writing.Domain
import SyncSpec (syncCursorSpec)
import System.Timeout (timeout)
import Test.Hspec
import Test.Hspec.QuickCheck (prop)
import qualified Test.QuickCheck as QC
import Text.Printf (printf)

accountA, accountB :: AccountId
accountA = fromJust (mkAccountId "fba009a3-bdc3-4675-8217-61c259bca6ee")
accountB = fromJust (mkAccountId "fba009a3-bdc3-4675-8217-61c259bca6ef")

opText :: T.Text
opText = "b7211b34-822e-4569-90f4-11b132c3dd98"

instant :: UTCTime
instant = parseTimeOrError True defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ" "2026-12-29T13:24:00.000Z"

req :: Int -> Int -> T.Text -> ArchiveRequest
req sid op t = ArchiveRequest (fromJust (mkSessionId (T.pack (printf "00000000-0000-4000-8000-%012d" sid)))) (fromJust (mkOperationId (T.pack (printf "11111111-1111-4111-8111-%012d" op)))) (either (error . show) id (mkOriginal t)) Nothing instant

-- Hard-coded disposable test endpoint. Never accept DATABASE_URL or external host.
withLab :: (Connection -> IO a) -> IO a
withLab =
  bracket (connectPostgreSQL "host=127.0.0.1 port=58717 dbname=mt_genesis_lab user=mt_app sslmode=disable connect_timeout=3") close
    . ( \action c -> do
          r <- query_ c "SELECT current_database(),current_user,inet_server_addr()::text,m.marker FROM public.lab_marker m" :: IO [(T.Text, T.Text, T.Text, T.Text)]
          unlessLab r
          action c
      )
  where
    unlessLab x = if x == [("mt_genesis_lab", "mt_app", "127.0.0.1/32", "GENESIS_SYNTHETIC_LAB_ONLY")] || x == [("mt_genesis_lab", "mt_app", "127.0.0.1", "GENESIS_SYNTHETIC_LAB_ONLY")] then pure () else fail "Not disposable test database"

-- Only the disposable lab role may access the synthetic login service.
withAuthLab :: (Connection -> IO a) -> IO a
withAuthLab action =
  bracket
    (connectPostgreSQL "host=127.0.0.1 port=58717 dbname=mt_genesis_lab user=mt_auth sslmode=disable connect_timeout=3")
    close
    $ \connection -> do
      marker <- query_ connection "SELECT current_database(), current_user, marker FROM public.lab_marker" :: IO [(T.Text, T.Text, T.Text)]
      if marker == [("mt_genesis_lab", "mt_auth", "GENESIS_SYNTHETIC_LAB_ONLY")]
        then action connection
        else fail "not synthetic auth lab"

withMaintenanceLab :: (Connection -> IO a) -> IO a
withMaintenanceLab action =
  bracket
    (connectPostgreSQL "host=127.0.0.1 port=58717 dbname=mt_genesis_lab user=mt_identity_maintenance sslmode=disable connect_timeout=3")
    close
    $ \connection -> do
      marker <- query_ connection "SELECT current_database(), current_user, marker FROM public.lab_marker" :: IO [(T.Text, T.Text, T.Text)]
      if marker == [("mt_genesis_lab", "mt_identity_maintenance", "GENESIS_SYNTHETIC_LAB_ONLY")]
        then action connection
        else fail "not synthetic maintenance lab"

pruneLoginArtifacts :: IO [(Int64, Int64)]
pruneLoginArtifacts = withMaintenanceLab $ \connection ->
  query_ connection "SELECT deleted_challenges, deleted_rate_keys FROM genesis.prune_expired_login_artifacts()"

expectJust :: Maybe a -> IO a
expectJust Nothing = expectationFailure "expected synthetic identity result" >> fail "identity result absent"
expectJust (Just value) = pure value

syntheticRateSecret :: IO RateLimitSecret
syntheticRateSecret = expectJust (mkRateLimitSecret (B.replicate 32 19))

issueSyntheticChallenge :: RateLimitSecret -> T.Text -> T.Text -> IO ChallengeDelivery
issueSyntheticChallenge secret caller email =
  withAuthLab $ \connection ->
    requestMagicLink connection secret caller email >>= expectRight >>= expectJust

redeemSyntheticChallenge :: ChallengeDelivery -> IO (Maybe SessionGrant)
redeemSyntheticChallenge delivery =
  withAuthLab $ \connection -> redeemMagicLink connection (deliveryToken delivery)

expectRight :: (Show e) => Either e a -> IO a
expectRight (Left e) = expectationFailure (show e) >> fail "Left"
expectRight (Right a) = pure a

isLeftE :: Either a b -> Bool
isLeftE (Left _) = True; isLeftE _ = False

fixtureText :: T.Text
fixtureText = "  Berlin.\r\n\nPersisch: عشق\nA\x0308 🪶 \0  "

main :: IO ()
main = do
  (ctxA, ctxB) <- bracket (connectPostgreSQL "host=127.0.0.1 port=58717 dbname=mt_genesis_lab user=mt_auth sslmode=disable connect_timeout=3") close $ \c -> do
    marker <- query_ c "SELECT current_database(),current_user,marker FROM public.lab_marker" :: IO [(T.Text, T.Text, T.Text)]
    if marker /= [("mt_genesis_lab", "mt_auth", "GENESIS_SYNTHETIC_LAB_ONLY")] then fail "not synthetic auth lab" else pure ()
    a <- authenticate c (T.replicate 64 "A")
    b <- authenticate c (T.replicate 64 "B")
    case (a, b) of (Just x, Just y) -> pure (x, y); _ -> fail "synthetic auth failed"
  hspec $ do
    syncCursorSpec
    describe "strict shared contract" $ do
      it "decodes exact TypeScript shared fixture including NUL, CRLF and Unicode" $ do
        raw <- B.readFile "contracts/fixtures/archive-request.json"
        r <- expectRight (decodeArchiveRequest raw opText)
        originalText (arOriginal r) `shouldBe` fixtureText
        originalBytes (arOriginal r) `shouldBe` TE.encodeUtf8 fixtureText
        originalDigest (arOriginal r) `shouldBe` "2221fc8cbc84e777839f523fe8e342682998cba53b73f5a3cb057aa8967f31dc"
      it "matches a canonical sorted JSON request fingerprint fixture" $ do
        raw <- B.readFile "contracts/fixtures/archive-request.json"
        r <- expectRight (decodeArchiveRequest raw opText)
        requestFingerprint r `shouldBe` B.pack [172, 28, 232, 31, 143, 28, 30, 168, 91, 157, 158, 88, 194, 250, 91, 216, 120, 102, 28, 94, 90, 16, 200, 79, 47, 236, 244, 226, 7, 110, 10, 12]
      it "matches literal cross-language receipt fixture" $ do
        raw <- B.readFile "contracts/fixtures/archive-request.json"
        r <- expectRight (decodeArchiveRequest raw opText)
        expBytes <- B.readFile "contracts/fixtures/archive-receipt.json"
        eitherDecodeStrict' expBytes `shouldBe` Right (receiptValue (ArchiveReceipt accountA (arSession r) (arOperation r) (originalDigest (arOriginal r)) (arCompleted r) 1842))
      it "rejects malformed unicode, wrong operation, unknown owner, duplicate escaped field, trailing bytes" $ do
        raw <- B.readFile "contracts/fixtures/archive-request.json"
        let extra = BC.concat ["{\"ownerId\":\"admin\",", B.drop 1 raw]
            dup = BC.concat ["{\"te\\u0078t\":\"wrong\",", B.drop 1 raw]
            bad = BC.concat ["{\"text\":\"\\ud800\",", B.drop 1 raw]
            invalidUtf8 = B.cons 255 raw
        forM_ [extra, dup, bad, invalidUtf8, raw <> " true"] $ \b -> isLeftE (decodeArchiveRequest b opText) `shouldBe` True
        isLeftE (decodeArchiveRequest raw "wrong") `shouldBe` True
      it "rejects raw escaped isolated high/low surrogate in otherwise valid JSON" $ do
        let prefix = "{\"sessionId\":\"c865fd8a-bd76-40bf-88b6-6b790fe90a49\",\"operationId\":\"b7211b34-822e-4569-90f4-11b132c3dd98\",\"schemaVersion\":1,\"startedAt\":null,\"completedAt\":\"2026-12-29T13:24:00.000Z\",\"text\":\""
        forM_ ["\\ud800", "\\udc00", "\\ud800x"] $ \str -> isLeftE (decodeArchiveRequest (prefix <> str <> "\"}") opText) `shouldBe` True
      it "rejects nested values, duplicate decoded keys, extra members and non-JSON trailing whitespace" $ do
        valid <- B.readFile "contracts/fixtures/archive-request.json"
        let inject prefix = BC.concat [prefix, B.drop 1 valid]
            invalidBodies =
              [ inject "{\"nested\":{\"text\":\"x\"},",
                inject "{\"nested\":[1,2],",
                inject "{\"te\\u0078t\":\"duplicate\",",
                inject "{\"schemaVersion\":1,",
                valid <> B.singleton 11,
                valid <> B.singleton 12
              ]
        forM_ invalidBodies $ \body ->
          either Just (const Nothing) (decodeArchiveRequest body opText) `shouldBe` Just InvalidJson
        isLeftE (decodeArchiveRequest (valid <> " \r\n\t") opText) `shouldBe` False
      it "enforces UTF16 and byte limits without trimming" $ do
        isLeftE (mkOriginal "") `shouldBe` True
        isLeftE (mkOriginal (T.replicate 2000001 "界")) `shouldBe` True
        o <- expectRight (mkOriginal (T.replicate 2000000 "界"))
        B.length (originalBytes o) `shouldBe` 6000000
        o2 <- expectRight (mkOriginal (T.replicate 300000 "🪶"))
        utf16Units o2 `shouldBe` 600000
        (originalText <$> mkOriginal " \r\n\0 ") `shouldBe` Right " \r\n\0 "
      it "keeps NUL only out of derived search projection" $ do
        o <- expectRight (mkOriginal fixtureText); T.any (== '\0') (originalText o) `shouldBe` True; T.any (== '\0') (searchProjection o) `shouldBe` False
    describe "explicit wire validation and cursor invariants" $ do
      it "rejects a non-canonical timestamp and a mismatched idempotency header with the same error categories" $ do
        originalWire <- B.readFile "contracts/fixtures/archive-request.json"
        let timestampPrefix = "2026-12-29T13:24:00.000Z"
            (beforeTimestamp, fromTimestamp) = BC.breakSubstring timestampPrefix originalWire
            malformedTimestamp =
              beforeTimestamp <> "2026-12-29T13:24:00Z" <> B.drop (B.length timestampPrefix) fromTimestamp
            rejection result = either Just (const Nothing) result
        B.null fromTimestamp `shouldBe` False
        rejection (decodeArchiveRequest malformedTimestamp opText) `shouldBe` Just InvalidTimestamp
        rejection (decodeArchiveRequest originalWire "wrong") `shouldBe` Just InvalidJson
      it "rejects noncontiguous, receding, oversized and inconsistent windows without an advance" $ do
        let session = arSession (req 1 1 "window fixture")
            invalidWindows =
              [ Window (-1) 0 [] True,
                Window 2 1 [] False,
                Window 0 2 [Change 2 session Archived] False,
                Window 0 2 [Change 1 session Archived, Change 1 session Archived] True,
                Window 0 1 [] True,
                Window 0 2 [Change 1 session Archived] False,
                Window 0 501 [Change n session Archived | n <- [1 .. 501]] False,
                Window maxBound maxBound [Change minBound session Archived] False
              ]
        forM_ invalidWindows $ \window -> do
          validateWindow window `shouldBe` False
          nextPosition window `shouldBe` Nothing
      it "accepts the final Int64 sequence without overflow" $ do
        let session = arSession (req 1 1 "window fixture")
            finalWindow = Window (maxBound - 1) maxBound [Change maxBound session Archived] False
        validateWindow finalWindow `shouldBe` True
        nextPosition finalWindow `shouldBe` Just maxBound
      prop "a contiguous bounded window advances to its exact last change" $
        QC.forAll (QC.choose (0, 100000 :: Int64)) $ \startSequence ->
          QC.forAll (QC.choose (0, 500 :: Int)) $ \size ->
            let session = arSession (req 1 1 "window fixture")
                finalSequence = startSequence + fromIntegral size
                window = Window startSequence finalSequence [Change n session Archived | n <- [startSequence + 1 .. finalSequence]] False
             in validateWindow window && nextPosition window == Just finalSequence
    describe "property-based original and projection invariants" $ do
      prop "valid scalar strings preserve exact bytes and UTF16 size" $ QC.forAll (QC.listOf1 (QC.arbitrary `QC.suchThat` (\x -> let n = ord x in n < 0xd800 || n > 0xdfff))) $ \xs ->
        let t = T.pack xs; expected = sum [if ord x > 0xffff then 2 else 1 | x <- xs]
         in case mkOriginal t of Left _ -> False; Right o -> originalText o == t && originalBytes o == TE.encodeUtf8 t && utf16Units o == expected
      prop "bounded chunks concatenate back to projection" $ QC.forAll (QC.listOf (QC.arbitrary `QC.suchThat` (\x -> let n = ord x in n < 0xd800 || n > 0xdfff))) $ \xs ->
        let text = T.map (\c -> if c == '\0' then '\xfffd' else c) (T.pack xs); chunks = projectionChunks text
         in T.concat chunks == text && all ((<= 16384) . B.length . TE.encodeUtf8) chunks
      it "bounds a huge whitespace-free supplementary scalar projection" $ do
        let text = T.replicate 10000 "🪶"; chunks = projectionChunks text
        T.concat chunks `shouldBe` text
        all ((<= 16384) . B.length . TE.encodeUtf8) chunks `shouldBe` True
    before_ (withLab $ \connection -> do _ <- query_ connection "SELECT public.lab_reset()::text" :: IO [Only T.Text]; pure ()) $
      describe "synthetic verified-email challenge and session issuance" $ do
        it "rejects a stale acquired context at the same fixed deadline as initial authentication" $ do
          let token = T.replicate 64 "A"
          withAuthLab $ \authConnection -> do
            originalContext <- authenticate authConnection token >>= expectJust
            digest <- expectJust (fingerprintPresentedToken token)
            _ <- query authConnection "SELECT public.lab_age_access_token(?)::text" (Only (Binary digest)) :: IO [Only T.Text]
            expired <- authenticate authConnection token
            (case expired of Nothing -> True; Just _ -> False) `shouldBe` True
            withLab $ \appConnection ->
              archiveSession appConnection originalContext accountA (req 8370 8370 "must not archive")
                `shouldReturn` Left InvalidCredential
        it "prunes bounded expired batches without blocking on locked rows or affecting active identity" $ do
          secret <- syntheticRateSecret
          activeDelivery <- issueSyntheticChallenge secret "synthetic-active" "active@example.invalid"
          withAuthLab $ \authConnection -> do
            _ <- query_ authConnection "SELECT public.lab_seed_old_login_artifacts()::text" :: IO [Only T.Text]
            withTransaction authConnection $ do
              _ <- query_ authConnection "SELECT public.lab_lock_old_login_artifacts()::text" :: IO [Only T.Text]
              timeout 3000000 pruneLoginArtifacts `shouldReturn` Just [(128, 128)]
              timeout 3000000 pruneLoginArtifacts `shouldReturn` Just [(1, 1)]
          pruneLoginArtifacts `shouldReturn` [(1, 1)]
          pruneLoginArtifacts `shouldReturn` [(0, 0)]
          grant <- redeemSyntheticChallenge activeDelivery >>= expectJust
          withAuthLab $ \authConnection -> do
            forM_ [1 .. 4 :: Int] $ \_ -> do
              admitted <- requestMagicLink authConnection secret "synthetic-active" "active@example.invalid"
              _ <- expectRight admitted >>= expectJust
              pure ()
            denied <- requestMagicLink authConnection secret "synthetic-active" "active@example.invalid"
            case denied of
              Right Nothing -> pure ()
              _ -> expectationFailure "cleanup must not reset the active address rate limit"
            authenticatedContext <- authenticate authConnection (grantAccessToken grant) >>= expectJust
            accountId authenticatedContext `shouldBe` grantAccount grant
          withAuthLab $ \authConnection -> do
            retainedContext <- authenticate authConnection (T.replicate 64 "C") >>= expectJust
            withLab $ \appConnection ->
              loadOriginal appConnection retainedContext (accountId retainedContext) (arSession (req 5200 5200 "retained"))
                `shouldReturn` Right (Just "retained after entitlement")

        it "creates a verified identity without merging a legacy email, stores only the token fingerprint, and rejects replay" $ do
          secret <- syntheticRateSecret
          delivery <- issueSyntheticChallenge secret "synthetic-caller-A" "writer@EXAMPLE.INVALID"
          deliveryEmail delivery `shouldBe` "writer@example.invalid"
          T.length (deliveryToken delivery) `shouldBe` 64
          withAuthLab $ \connection -> do
            challengeAsAccess <- authenticate connection (deliveryToken delivery)
            (case challengeAsAccess of Nothing -> True; Just _ -> False) `shouldBe` True
          grant <- redeemSyntheticChallenge delivery >>= expectJust
          (grantAccount grant == accountA) `shouldBe` False
          T.length (grantAccessToken grant) `shouldBe` 64
          withAuthLab $ \connection -> do
            authenticated <- authenticate connection (grantAccessToken grant) >>= expectJust
            accountId authenticated `shouldBe` grantAccount grant
            accessAsChallenge <- redeemMagicLink connection (grantAccessToken grant)
            (case accessAsChallenge of Nothing -> True; Just _ -> False) `shouldBe` True
            tokenDigest <- expectJust (fingerprintPresentedToken (grantAccessToken grant))
            stored <-
              query
                connection
                "SELECT public.lab_session_expiry(?, ?)"
                (Binary tokenDigest, accountUUID (grantAccount grant)) ::
                IO [Only (Maybe UTCTime)]
            stored `shouldBe` [Only (Just (grantExpiresAt grant))]
            withLab $ \appConnection ->
              archiveSession appConnection authenticated (grantAccount grant) (req 8400 8400 "new free account")
                `shouldReturn` Left CloudNotEntitled
            revokeToken connection (grantAccessToken grant) `shouldReturn` True
            afterRevoke <- authenticate connection (grantAccessToken grant)
            (case afterRevoke of Nothing -> True; Just _ -> False) `shouldBe` True
          replay <- redeemSyntheticChallenge delivery
          (case replay of Nothing -> True; Just _ -> False) `shouldBe` True

        it "rejects expired and malformed challenges without admitting a credential" $ do
          secret <- syntheticRateSecret
          delivery <- issueSyntheticChallenge secret "synthetic-caller-B" "expired@example.invalid"
          digest <- expectJust (fingerprintPresentedToken (deliveryToken delivery))
          withAuthLab $ \connection -> do
            _ <- query connection "SELECT public.lab_expire_login_challenge(?)::text" (Only (Binary digest)) :: IO [Only T.Text]
            expired <- redeemMagicLink connection (deliveryToken delivery)
            (case expired of Nothing -> True; Just _ -> False) `shouldBe` True
            malformed <- redeemMagicLink connection "not-issued"
            (case malformed of Nothing -> True; Just _ -> False) `shouldBe` True

        it "rejects a deleting account both during token authentication and subsequent challenge redemption" $ do
          secret <- syntheticRateSecret
          firstDelivery <- issueSyntheticChallenge secret "synthetic-caller-deleting" "closed@example.invalid"
          grant <- redeemSyntheticChallenge firstDelivery >>= expectJust
          nextDelivery <- issueSyntheticChallenge secret "synthetic-caller-deleting" "closed@example.invalid"
          withAuthLab $ \connection -> do
            _ <- query connection "SELECT public.lab_mark_account_deleting(?)::text" (Only (accountUUID (grantAccount grant))) :: IO [Only T.Text]
            closedContext <- authenticate connection (grantAccessToken grant)
            (case closedContext of Nothing -> True; Just _ -> False) `shouldBe` True
            closedGrant <- redeemMagicLink connection (deliveryToken nextDelivery)
            (case closedGrant of Nothing -> True; Just _ -> False) `shouldBe` True
        it "permits exactly one simultaneous redemption of a challenge" $ do
          secret <- syntheticRateSecret
          delivery <- issueSyntheticChallenge secret "synthetic-caller-C" "one-use@example.invalid"
          results <- mapConcurrently (\_ -> redeemSyntheticChallenge delivery) [1, 2 :: Int]
          length [() | Just _ <- results] `shouldBe` 1

        it "separate concurrent challenges for the same verified email share one account" $ do
          secret <- syntheticRateSecret
          first <- issueSyntheticChallenge secret "synthetic-caller-D" "same@example.invalid"
          second <- issueSyntheticChallenge secret "synthetic-caller-E" "same@EXAMPLE.INVALID"
          results <- mapConcurrently redeemSyntheticChallenge [first, second]
          case results of
            [Just firstGrant, Just secondGrant] -> do
              grantAccount firstGrant `shouldBe` grantAccount secondGrant
              (grantAccessToken firstGrant == grantAccessToken secondGrant) `shouldBe` False
            _ -> expectationFailure "both independently verified challenges should redeem"

        it "bounds concurrent address and caller requests using normalized address keys" $ do
          secret <- syntheticRateSecret
          addressResults <-
            mapConcurrently
              ( \number -> withAuthLab $ \connection ->
                  requestMagicLink
                    connection
                    secret
                    (T.pack (printf "caller-%d" number))
                    (if even number then "limits@example.invalid" else "limits@EXAMPLE.INVALID")
              )
              [1 .. 6 :: Int]
          length [() | Right (Just _) <- addressResults] `shouldBe` 5
          callerResults <-
            mapM
              ( \number -> withAuthLab $ \connection ->
                  requestMagicLink connection secret "same-caller" (T.pack (printf "distinct-%d@example.invalid" number))
              )
              [1 .. 21 :: Int]
          length [() | Right (Just _) <- callerResults] `shouldBe` 20
          withAuthLab $ \connection -> do
            _ <- query_ connection "SELECT public.lab_expire_login_rate_buckets()::text" :: IO [Only T.Text]
            renewed <- requestMagicLink connection secret "same-caller" "limits@example.invalid"
            (case renewed of Right (Just _) -> True; _ -> False) `shouldBe` True
          invalid <- withAuthLab $ \connection ->
            requestMagicLink connection secret "synthetic" "bad address"
          (case invalid of Left InvalidEmailAddress -> True; _ -> False) `shouldBe` True

        it "rolls back challenge consumption and account creation if session insertion fails" $ do
          secret <- syntheticRateSecret
          delivery <- issueSyntheticChallenge secret "synthetic-caller-F" "rollback@example.invalid"
          challengeDigest <- expectJust (fingerprintPresentedToken (deliveryToken delivery))
          existingDigest <- expectJust (fingerprintPresentedToken (T.replicate 64 "A"))
          withAuthLab $ \connection -> do
            failed <-
              try
                ( query
                    connection
                    "SELECT account_id, session_expires_at FROM genesis.redeem_login_challenge(?, ?)"
                    (Binary challengeDigest, Binary existingDigest) ::
                    IO [(UUID.UUID, UTCTime)]
                ) ::
                IO (Either SqlError [(UUID.UUID, UTCTime)])
            case failed of
              Left sqlErrorValue -> sqlState sqlErrorValue `shouldBe` "23505"
              Right _ -> expectationFailure "duplicate session digest must roll back"
          _ <- redeemSyntheticChallenge delivery >>= expectJust
          pure ()

        it "denies raw session issuance and challenge state mutation by the auth runtime" $ withAuthLab $ \connection -> do
          rawInsert <-
            try
              ( execute_
                  connection
                  "INSERT INTO genesis.auth_sessions (token_hash, owner_id, family_id, expires_at, last_seen_at) SELECT sha256(convert_to('synthetic', 'UTF8')), 'fba009a3-bdc3-4675-8217-61c259bca6ee', gen_random_uuid(), now(), now()"
              ) ::
              IO (Either SqlError Int64)
          rawUpdate <- try (execute_ connection "UPDATE genesis.auth_sessions SET last_seen_at = now()") :: IO (Either SqlError Int64)
          rawChallenge <- try (execute_ connection "UPDATE genesis.login_challenges SET used_at = now()") :: IO (Either SqlError Int64)
          forM_ [rawInsert, rawUpdate, rawChallenge] $ \result ->
            case result of
              Left denied -> sqlState denied `shouldBe` "42501"
              Right _ -> expectationFailure "raw identity mutation unexpectedly permitted"

    before_ (withLab $ \c -> do _ <- query_ c "SELECT public.lab_reset()::text" :: IO [Only T.Text]; pure ()) $ describe "native PostgreSQL role and transactional archive" $ do
      it "round-trips fixture, original exact bytes, first commit and replay stable" $ withLab $ \c -> do
        raw <- B.readFile "contracts/fixtures/archive-request.json"
        r <- expectRight (decodeArchiveRequest raw opText)
        a <- archiveSession c ctxA accountA r >>= expectRight
        b <- archiveSession c ctxA accountA r >>= expectRight
        createdNew a `shouldBe` True
        createdNew b `shouldBe` False
        archiveReceipt a `shouldBe` archiveReceipt b
        receiptSequence (archiveReceipt a) `shouldBe` 1
        loadOriginal c ctxA accountA (arSession r) `shouldReturn` Right (Just (TE.encodeUtf8 fixtureText))
      it "native database computes exact digest and separate NUL-safe search projection" $ withLab $ \c -> do
        raw <- B.readFile "contracts/fixtures/archive-request.json"
        r <- expectRight (decodeArchiveRequest raw opText)
        _ <- archiveSession c ctxA accountA r >>= expectRight
        projectOne c ctxA `shouldReturn` Indexed
        withTransaction c $ do
          _ <- query c "SELECT set_config('app.owner_id', ?, true)" (Only (UUID.toText (accountUUID accountA))) :: IO [Only T.Text]
          rows <- query c "SELECT encode(o.original_sha256,'hex'),p.text_for_search,o.utf16_units FROM genesis.originals o JOIN genesis.search_projection p USING(owner_id,session_id) WHERE o.owner_id=? AND o.session_id=?" (accountUUID accountA, sessionUUID (arSession r)) :: IO [(T.Text, T.Text, Int)]
          rows `shouldBe` [(originalDigest (arOriginal r), searchProjection (arOriginal r), utf16Units (arOriginal r))]
          forbidden <- query c "SELECT count(*) FROM genesis.originals WHERE owner_id=?" (Only (accountUUID accountB)) :: IO [Only Int64]
          forbidden `shouldBe` [Only 0]
      it "seeds exact original and verified identity for recovery" $ withLab $ \connection -> do
        raw <- B.readFile "contracts/fixtures/archive-request.json"
        request <- expectRight (decodeArchiveRequest raw opText)
        _ <- archiveSession connection ctxA accountA request >>= expectRight
        projectOne connection ctxA `shouldReturn` Indexed
        let cursorKey = fromJust (mkCursorSecret (B.replicate 32 29))
        snapshot <- recoverSnapshotPage connection ctxA accountA cursorKey Nothing >>= expectRight
        length (recoveredSessions snapshot) `shouldBe` 1
        secret <- syntheticRateSecret
        delivery <- issueSyntheticChallenge secret "synthetic-restore-caller" "restore@example.invalid"
        grant <- redeemSyntheticChallenge delivery >>= expectJust
        withAuthLab $ \authConnection -> do
          verified <- authenticate authConnection (grantAccessToken grant) >>= expectJust
          accountId verified `shouldBe` grantAccount grant
      it "denies caller account mismatch and other owner's original" $ withLab $ \c -> do
        let a = req 77 77 "OWNER A ONLY"
        _ <- archiveSession c ctxA accountA a >>= expectRight
        archiveSession c ctxA accountB a `shouldReturn` Left WrongAccount
        loadOriginal c ctxB accountB (arSession a) `shouldReturn` Right Nothing
      it "same operation and UUID in another account independent; distinct IDs same text allowed" $ withLab $ \c -> do
        let a = req 78 78 "same text"
        a1 <- archiveSession c ctxA accountA a >>= expectRight
        b1 <- archiveSession c ctxB accountB a >>= expectRight
        createdNew a1 `shouldBe` True
        createdNew b1 `shouldBe` True
        a2 <- archiveSession c ctxA accountA (req 79 79 "same text") >>= expectRight
        createdNew a2 `shouldBe` True
      it "rejects same op changed payload and same UUID with different bytes, new op exact existing UUID no extra change" $ withLab $ \c -> do
        let a = req 80 80 "x \r\n"
        first <- archiveSession c ctxA accountA a >>= expectRight
        archiveSession c ctxA accountA (req 80 80 "x\r\n") `shouldReturn` Left OperationConflict
        archiveSession c ctxA accountA (req 80 81 "x\r\n") `shouldReturn` Left OperationConflict
        replay <- archiveSession c ctxA accountA (req 80 82 "x \r\n") >>= expectRight
        createdNew replay `shouldBe` False
        receiptSequence (archiveReceipt replay) `shouldBe` receiptSequence (archiveReceipt first)
      it "owner context does not survive transaction and app cannot update original" $ withLab $ \c -> do
        _ <- archiveSession c ctxA accountA (req 81 83 "protected") >>= expectRight
        rows <- query_ c "SELECT count(*) FROM genesis.originals" :: IO [Only Int64]
        rows `shouldBe` [Only 0]
        denied <- try (execute_ c "UPDATE genesis.originals SET original_utf8='bad'") :: IO (Either SqlError Int64)
        denied `shouldSatisfy` isLeftE
      it "purged session and operation tombstones reject old requests" $ withLab $ \c -> do
        archiveSession c ctxA accountA (req 900 900 "purged session") `shouldReturn` Left SessionPurged
        archiveSession c ctxA accountA (req 901 901 "purged operation") `shouldReturn` Left SessionPurged
      it "injected receipt failure rolls back root, projection, counter; next request remains gapless" $ withLab $ \c -> do
        beforeWindow <- pullWindow c ctxA accountA 0 Nothing 500 >>= expectRight
        let failing = req 999 999 "rollback target"
        failure <- try (archiveSession c ctxA accountA failing) :: IO (Either SqlError (Either DomainError ArchiveResult))
        failure `shouldSatisfy` isLeftE
        loadOriginal c ctxA accountA (arSession failing) `shouldReturn` Right Nothing
        afterWindow <- pullWindow c ctxA accountA 0 Nothing 500 >>= expectRight
        highWater afterWindow `shouldBe` highWater beforeWindow
        ok <- archiveSession c ctxA accountA (req 1000 1000 "after failure") >>= expectRight
        receiptSequence (archiveReceipt ok) `shouldBe` highWater beforeWindow + 1
      it "100 duplicate operations through ten simultaneous connections save exactly once" $ do
        let a = req 1110 1110 "duplicate concurrency"
        batches <- mapConcurrently (\_ -> withLab $ \c -> replicateM 10 (archiveSession c ctxA accountA a >>= expectRight)) [1 .. 10 :: Int]
        let results = concat batches
        length (filter createdNew results) `shouldBe` 1
        length results `shouldBe` 100
        case results of
          [] -> expectationFailure "expected committed archive receipts"
          firstResult : _ ->
            map archiveReceipt results `shouldBe` replicate 100 (archiveReceipt firstResult)
      it "100 distinct IDs with identical text all append exactly once" $ do
        batches <- mapConcurrently (\k -> withLab $ \c -> mapM (\n -> archiveSession c ctxA accountA (req n n "same exact content") >>= expectRight) [2000 + 10 * k .. 2009 + 10 * k]) [0 .. 9 :: Int]
        length (filter createdNew (concat batches)) `shouldBe` 100
      it "commit-ordered window drains without gap; second account different count; frozen high-water" $ withLab $ \c -> do
        forM_ [6000 .. 6104 :: Int] $ \n -> archiveSession c ctxA accountA (req n n "window fixture") >>= expectRight >> pure ()
        _ <- archiveSession c ctxB accountB (req 7000 7000 "other account fixture") >>= expectRight
        first <- pullWindow c ctxA accountA 0 Nothing 13 >>= expectRight
        highWater first `shouldSatisfy` (> 100)
        validateWindow first `shouldBe` True
        let drain w = if hasMore w then pullWindow c ctxA accountA (fromJust (nextPosition w)) (Just (highWater first)) 13 >>= expectRight >>= drain else pure w
        _ <- archiveSession c ctxA accountA (req 4000 4000 "late event") >>= expectRight
        lastPage <- drain first
        nextPosition lastPage `shouldBe` Just (highWater first)
        next <- pullWindow c ctxA accountA (highWater first) Nothing 13 >>= expectRight
        length (changes next) `shouldBe` 1
        other <- pullWindow c ctxB accountB 0 Nothing 500 >>= expectRight
        highWater other `shouldBe` 1

      it "signed pagination remains frozen while independent PostgreSQL writers append" $ withLab $ \reader -> do
        let key = fromJust (mkCursorSecret (B.replicate 32 29))
            pull cursor = pullChangesPage reader ctxA accountA key cursor 4 >>= expectRight
        forM_ [8100 .. 8119 :: Int] $ \n ->
          archiveSession reader ctxA accountA (req n n "frozen fixture") >>= expectRight >> pure ()
        firstPage <- pull Nothing
        let frozen = highWater (pageWindow firstPage)
            drain current
              | hasMore (pageWindow current) = do
                  following <- pull (Just (pageNextCursor current))
                  highWater (pageWindow following) `shouldBe` frozen
                  (changes (pageWindow current) ++) <$> drain following
              | otherwise = pure (changes (pageWindow current))
        let appendOnIndependentConnections =
              mapConcurrently
                ( \number -> withLab $ \connection ->
                    archiveSession
                      connection
                      ctxA
                      accountA
                      (req number number "concurrent append")
                      >>= expectRight
                )
                [8200 .. 8239 :: Int]
        observed <- withAsync appendOnIndependentConnections $ \writer -> do
          frozenChanges <- drain firstPage
          _ <- wait writer
          pure frozenChanges
        map sequenceNumber observed `shouldBe` [1 .. frozen]
        all ((== Archived) . changeEvent) observed `shouldBe` True
        openWindow <- pullChangesPage reader ctxA accountA key Nothing 500 >>= expectRight
        highWater (pageWindow openWindow) `shouldBe` frozen + 40

      it "accepts a large valid original with 180000 distinct lexical terms; indexes after commit" $ withLab $ \c -> do
        let text = T.unwords [T.pack (printf "w%07d" n) | n <- [1 .. 180000 :: Int]]; r = req 5000 5000 text
        T.length text `shouldSatisfy` (< 2000000)
        result <- archiveSession c ctxA accountA r >>= expectRight
        createdNew result `shouldBe` True
        loadOriginal c ctxA accountA (arSession r) `shouldReturn` Right (Just (TE.encodeUtf8 text))
        let drain = do x <- projectOne c ctxA; case x of NoPendingJob -> pure (); Indexed -> drain; _ -> expectationFailure (show x)
        drain
        withTransaction c $ do
          _ <- query c "SELECT set_config('app.owner_id', ?, true)" (Only (UUID.toText (accountUUID accountA))) :: IO [Only T.Text]
          chunks <- query c "SELECT text_for_search FROM genesis.search_chunks WHERE owner_id=? AND session_id=? ORDER BY chunk_no" (accountUUID accountA, sessionUUID (arSession r)) :: IO [Only T.Text]
          let part = map fromOnly chunks
          length part `shouldSatisfy` (> 1)
          T.concat part `shouldBe` text
          all ((<= 16384) . B.length . TE.encodeUtf8) part `shouldBe` True
      it "projection failure never affects committed archive; retry succeeds without duplicate or change" $ withLab $ \c -> do
        let r = req 5100 5100 "deferred projection recovery"
        result <- archiveSession c ctxA accountA r >>= expectRight
        projectOne c ctxA `shouldReturn` RetryScheduled
        loadOriginal c ctxA accountA (arSession r) `shouldReturn` Right (Just (TE.encodeUtf8 "deferred projection recovery"))
        replay <- archiveSession c ctxA accountA r >>= expectRight
        archiveReceipt replay `shouldBe` archiveReceipt result
        withTransaction c $ do
          _ <- query c "SELECT set_config('app.owner_id', ?, true)" (Only (UUID.toText (accountUUID accountA))) :: IO [Only T.Text]
          state <- query c "SELECT state,attempts,last_error FROM genesis.search_jobs WHERE owner_id=? AND session_id=?" (accountUUID accountA, sessionUUID (arSession r)) :: IO [(T.Text, Int, Maybe T.Text)]
          state `shouldBe` [("pending", 1, Just "projection_failed")]
          chunks <- query c "SELECT count(*) FROM genesis.search_chunks WHERE owner_id=? AND session_id=?" (accountUUID accountA, sessionUUID (arSession r)) :: IO [Only Int64]
          chunks `shouldBe` [Only 0]
          _ <- execute c "UPDATE genesis.search_jobs SET next_attempt_at=clock_timestamp() WHERE owner_id=? AND session_id=?" (accountUUID accountA, sessionUUID (arSession r))
          pure ()
        projectOne c ctxA `shouldReturn` Indexed
        loadOriginal c ctxA accountA (arSession r) `shouldReturn` Right (Just (TE.encodeUtf8 "deferred projection recovery"))
      it "active identity can read retained original without upload entitlement, sync and new archival denied" $ withLab $ \c -> do
        mc <- bracket (connectPostgreSQL "host=127.0.0.1 port=58717 dbname=mt_genesis_lab user=mt_auth sslmode=disable connect_timeout=3") close $ \auth -> authenticate auth (T.replicate 64 "C")
        case mc of
          Nothing -> expectationFailure "synthetic auth missing"
          Just ctxC -> do
            let a = accountId ctxC; r = req 5201 5201 "not entitled"; sid = fromJust (mkSessionId "00000000-0000-4000-8000-000000005200")
            loadOriginal c ctxC a sid `shouldReturn` Right (Just (TE.encodeUtf8 "retained after entitlement"))
            archiveSession c ctxC a r `shouldReturn` Left CloudNotEntitled
            pullWindow c ctxC a 0 Nothing 500 `shouldReturn` Left CloudNotEntitled
      it "auth role cannot read manuscripts and revoked credential invalidates old context" $ withLab $ \c -> do
        bracket (connectPostgreSQL "host=127.0.0.1 port=58717 dbname=mt_genesis_lab user=mt_auth sslmode=disable connect_timeout=3") close $ \auth -> do
          invalid <- authenticate auth (T.replicate 64 "Z")
          case invalid of Nothing -> pure (); Just _ -> expectationFailure "unknown token accepted"
          forbidden <- try (query_ auth "SELECT original_utf8 FROM genesis.originals" :: IO [Only (Binary B.ByteString)]) :: IO (Either SqlError [Only (Binary B.ByteString)])
          forbidden `shouldSatisfy` isLeftE
          revokeToken auth (T.replicate 64 "B") `shouldReturn` True
          again <- authenticate auth (T.replicate 64 "B")
          case again of Nothing -> pure (); Just _ -> expectationFailure "revoked token accepted"
        loadOriginal c ctxB accountB (arSession (req 78 78 "same text")) `shouldReturn` Left InvalidCredential

      it "exact new operation for known UUID uses immutable archive reference without retained change" $ withLab $ \c -> do
        md <- bracket (connectPostgreSQL "host=127.0.0.1 port=58717 dbname=mt_genesis_lab user=mt_auth sslmode=disable connect_timeout=3") close $ \auth -> authenticate auth (T.replicate 64 "D")
        case md of
          Nothing -> expectationFailure "synthetic auth missing"
          Just ctxD -> do
            let a = accountId ctxD; r = req 5300 5301 "retained reference"
            existing <- archiveSession c ctxD a r >>= expectRight
            createdNew existing `shouldBe` False
            receiptSequence (archiveReceipt existing) `shouldBe` 1
            again <- archiveSession c ctxD a r >>= expectRight
            archiveReceipt again `shouldBe` archiveReceipt existing

      it "shared read lock permits another concurrent read under the same owner" $ withLab $ \c -> do
        let r = req 5400 5400 "parallel read"
        _ <- archiveSession c ctxA accountA r >>= expectRight
        withTransaction c $ do
          _ <- query c "SELECT set_config('app.owner_id', ?, true)" (Only (UUID.toText (accountUUID accountA))) :: IO [Only T.Text]
          _ <- query c "SELECT owner_id::text FROM genesis.accounts WHERE owner_id=? FOR SHARE" (Only (accountUUID accountA)) :: IO [Only T.Text]
          result <- timeout 2000000 (withLab (\other -> loadOriginal other ctxA accountA (arSession r)))
          result `shouldBe` Just (Right (Just (TE.encodeUtf8 "parallel read")))
      it "expiry checks actual clock even inside earlier transaction" $ withLab $ \c -> withTransaction c $ do
        _ <- query c "SELECT set_config('app.owner_id', ?, true)" (Only (UUID.toText (accountUUID accountA))) :: IO [Only T.Text]
        _ <- query c "SELECT public.lab_expire_soon(?)::text" (Only (accountUUID accountA)) :: IO [Only T.Text]
        _ <- query_ c "SELECT pg_sleep(0.25)::text" :: IO [Only T.Text]
        E.requireCapability c (accountUUID accountA) E.ArchiveSession `shouldReturn` Left CloudNotEntitled
        E.requireCapability c (accountUUID accountA) E.ReadOwnArchive `shouldReturn` Right ()
      it "revocation under owner lock makes concurrent stale write fail after commit" $ do
        ready <- newEmptyMVar
        let r = req 5500 5500 "must not archive after revocation"
        work <- bracket (connectPostgreSQL "host=127.0.0.1 port=58717 dbname=mt_genesis_lab user=mt_auth sslmode=disable connect_timeout=3") close $ \auth -> withTransaction auth $ do
          revokeToken auth (T.replicate 64 "B") `shouldReturn` True
          a <- async $ withLab $ \c -> do putMVar ready (); archiveSession c ctxB accountB r
          takeMVar ready
          pure a
        wait work `shouldReturn` Left InvalidCredential
