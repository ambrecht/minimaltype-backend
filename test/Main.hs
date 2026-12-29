{-# LANGUAGE OverloadedStrings #-}
module Main (main) where
import Core.Types
import Core.Error
import Modules.Writing.Domain
import Modules.Sync.Domain
import Infrastructure.HTTP.Json
import Infrastructure.DB.Archive
import Control.Exception (bracket, try)
import Control.Monad (forM_,replicateM)
import Control.Concurrent.Async (mapConcurrently)
import Data.Aeson (eitherDecodeStrict')
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.UUID as UUID
import Data.Int (Int64)
import Data.Maybe (fromJust)
import Data.Time (UTCTime)
import Data.Time.Format (parseTimeOrError,defaultTimeLocale)
import Database.PostgreSQL.Simple
import Test.Hspec
import Text.Printf (printf)

accountA,accountB :: AccountId
accountA=fromJust(mkAccountId "fba009a3-bdc3-4675-8217-61c259bca6ee")
accountB=fromJust(mkAccountId "fba009a3-bdc3-4675-8217-61c259bca6ef")
ctxA,ctxB :: AccountContext
ctxA=verifiedAccount accountA; ctxB=verifiedAccount accountB
opText :: T.Text
opText="b7211b34-822e-4569-90f4-11b132c3dd98"
instant :: UTCTime
instant=parseTimeOrError True defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ" "2026-12-29T13:24:00.000Z"
req :: Int -> Int -> T.Text -> ArchiveRequest
req sid op t=ArchiveRequest (fromJust(mkSessionId(T.pack(printf "00000000-0000-4000-8000-%012d" sid)))) (fromJust(mkOperationId(T.pack(printf "11111111-1111-4111-8111-%012d" op)))) (either (error.show) id (mkOriginal t)) Nothing instant

-- Hard-coded disposable test endpoint. Never accept DATABASE_URL or external host.
withLab :: (Connection->IO a)->IO a
withLab=bracket (connectPostgreSQL "host=127.0.0.1 port=58717 dbname=mt_genesis_lab user=mt_app sslmode=disable connect_timeout=3") close . (\action c->do
 r<-query_ c "SELECT current_database(),current_user,inet_server_addr()::text,m.marker FROM public.lab_marker m"::IO [(T.Text,T.Text,T.Text,T.Text)]
 unlessLab r
 action c)
 where unlessLab x=if x==[("mt_genesis_lab","mt_app","127.0.0.1/32","GENESIS_SYNTHETIC_LAB_ONLY")] || x==[("mt_genesis_lab","mt_app","127.0.0.1","GENESIS_SYNTHETIC_LAB_ONLY")] then pure () else fail "Not disposable test database"
expectRight :: Show e => Either e a -> IO a
expectRight (Left e)=expectationFailure(show e)>>fail "Left"
expectRight (Right a)=pure a
isLeftE :: Either a b -> Bool
isLeftE (Left _)=True;isLeftE _=False
fixtureText :: T.Text
fixtureText="  Berlin.\r\n\nPersisch: عشق\nA\x0308 🪶 \0  "

main :: IO ()
main=hspec $ do
 describe "strict shared contract" $ do
   it "decodes exact TypeScript shared fixture including NUL, CRLF and Unicode" $ do
     raw<-B.readFile "contracts/fixtures/archive-request.json"; r<-expectRight(decodeArchiveRequest raw opText)
     originalText(arOriginal r) `shouldBe` fixtureText
     originalBytes(arOriginal r) `shouldBe` TE.encodeUtf8 fixtureText
     originalDigest(arOriginal r) `shouldBe` "2221fc8cbc84e777839f523fe8e342682998cba53b73f5a3cb057aa8967f31dc"
   it "matches a canonical sorted JSON request fingerprint fixture" $ do
     raw<-B.readFile "contracts/fixtures/archive-request.json";r<-expectRight(decodeArchiveRequest raw opText)
     requestFingerprint r `shouldBe` B.pack [172,28,232,31,143,28,30,168,91,157,158,88,194,250,91,216,120,102,28,94,90,16,200,79,47,236,244,226,7,110,10,12]
   it "matches literal cross-language receipt fixture" $ do
     raw<-B.readFile "contracts/fixtures/archive-request.json";r<-expectRight(decodeArchiveRequest raw opText)
     expBytes<-B.readFile "contracts/fixtures/archive-receipt.json"
     eitherDecodeStrict' expBytes `shouldBe` Right(receiptValue(ArchiveReceipt accountA (arSession r)(arOperation r)(originalDigest(arOriginal r))(arCompleted r)1842))
   it "rejects malformed unicode, wrong operation, unknown owner, duplicate escaped field, trailing bytes" $ do
     raw<-B.readFile "contracts/fixtures/archive-request.json"
     let extra=BC.concat ["{\"ownerId\":\"admin\",", B.drop 1 raw]
         dup=BC.concat["{\"te\\u0078t\":\"wrong\",",B.drop 1 raw]
         bad=BC.concat["{\"text\":\"\\ud800\",", B.drop 1 raw]
         invalidUtf8=B.cons 255 raw
     forM_ [extra,dup,bad,invalidUtf8,raw<>" true"] $ \b->isLeftE(decodeArchiveRequest b opText) `shouldBe` True
     isLeftE(decodeArchiveRequest raw "wrong") `shouldBe` True
   it "rejects raw escaped isolated high/low surrogate in otherwise valid JSON" $ do
     let prefix="{\"sessionId\":\"c865fd8a-bd76-40bf-88b6-6b790fe90a49\",\"operationId\":\"b7211b34-822e-4569-90f4-11b132c3dd98\",\"schemaVersion\":1,\"startedAt\":null,\"completedAt\":\"2026-12-29T13:24:00.000Z\",\"text\":\""
     forM_ ["\\ud800","\\udc00","\\ud800x"] $ \str -> isLeftE(decodeArchiveRequest (prefix<>str<>"\"}") opText) `shouldBe` True
   it "enforces UTF16 and byte limits without trimming" $ do
     isLeftE(mkOriginal "") `shouldBe` True
     isLeftE(mkOriginal (T.replicate 2000001 "界")) `shouldBe` True
     o<-expectRight(mkOriginal(T.replicate 2000000 "界"));B.length(originalBytes o) `shouldBe` 6000000
     o2<-expectRight(mkOriginal(T.replicate 300000 "🪶"));utf16Units o2 `shouldBe` 600000
     (originalText <$> mkOriginal " \r\n\0 ") `shouldBe` Right " \r\n\0 "
   it "keeps NUL only out of derived search projection" $ do
     o<-expectRight(mkOriginal fixtureText); T.any(=='\0')(originalText o) `shouldBe` True; T.any(=='\0')(searchProjection o) `shouldBe` False
 describe "native PostgreSQL role and transactional archive" $ do
   it "round-trips fixture, original exact bytes, first commit and replay stable" $ withLab $ \c->do
      raw<-B.readFile "contracts/fixtures/archive-request.json";r<-expectRight(decodeArchiveRequest raw opText)
      a<-archiveSession c ctxA accountA r >>= expectRight
      b<-archiveSession c ctxA accountA r >>= expectRight
      createdNew a `shouldBe` True; createdNew b `shouldBe` False; archiveReceipt a `shouldBe` archiveReceipt b
      receiptSequence(archiveReceipt a) `shouldBe` 1
      loadOriginal c ctxA accountA (arSession r) `shouldReturn` Right(Just(TE.encodeUtf8 fixtureText))
   it "native database computes exact digest and separate NUL-safe search projection" $ withLab $ \c->do
      raw<-B.readFile "contracts/fixtures/archive-request.json"; r<-expectRight(decodeArchiveRequest raw opText)
      withTransaction c $ do
        _<-query c "SELECT set_config('app.owner_id', ?, true)" (Only(UUID.toText(accountUUID accountA)))::IO [Only T.Text]
        rows<-query c "SELECT encode(o.original_sha256,'hex'),p.text_for_search,o.utf16_units FROM genesis.originals o JOIN genesis.search_projection p USING(owner_id,session_id) WHERE o.owner_id=? AND o.session_id=?" (accountUUID accountA,sessionUUID(arSession r))::IO [(T.Text,T.Text,Int)]
        rows `shouldBe` [(originalDigest(arOriginal r),searchProjection(arOriginal r),utf16Units(arOriginal r))]
        forbidden<-query c "SELECT count(*) FROM genesis.originals WHERE owner_id=?" (Only(accountUUID accountB))::IO [Only Int64]
        forbidden `shouldBe` [Only 0]
   it "denies caller account mismatch and other owner's original" $ withLab $ \c->do
      let a=req 77 77 "OWNER A ONLY"
      _<-archiveSession c ctxA accountA a >>= expectRight
      archiveSession c ctxA accountB a `shouldReturn` Left WrongAccount
      loadOriginal c ctxB accountB (arSession a) `shouldReturn` Right Nothing
   it "same operation and UUID in another account independent; distinct IDs same text allowed" $ withLab $ \c->do
      let a=req 78 78 "same text"
      a1<-archiveSession c ctxA accountA a >>= expectRight
      b1<-archiveSession c ctxB accountB a >>= expectRight
      createdNew a1 `shouldBe` True;createdNew b1 `shouldBe` True
      a2<-archiveSession c ctxA accountA (req 79 79 "same text") >>= expectRight;createdNew a2 `shouldBe` True
   it "rejects same op changed payload and same UUID with different bytes, new op exact existing UUID no extra change" $ withLab $ \c->do
      let a=req 80 80 "x \r\n"
      first<-archiveSession c ctxA accountA a >>= expectRight
      archiveSession c ctxA accountA (req 80 80 "x\r\n") `shouldReturn` Left OperationConflict
      archiveSession c ctxA accountA (req 80 81 "x\r\n") `shouldReturn` Left OperationConflict
      replay<-archiveSession c ctxA accountA (req 80 82 "x \r\n") >>= expectRight
      createdNew replay `shouldBe` False; receiptSequence(archiveReceipt replay) `shouldBe` receiptSequence(archiveReceipt first)
   it "owner context does not survive transaction and app cannot update original" $ withLab $ \c->do
      _<-archiveSession c ctxA accountA (req 81 83 "protected") >>= expectRight
      rows<-query_ c "SELECT count(*) FROM genesis.originals"::IO [Only Int64];rows `shouldBe` [Only 0]
      denied<-try(execute_ c "UPDATE genesis.originals SET original_utf8='bad'")::IO(Either SqlError Int64)
      denied `shouldSatisfy` isLeftE
   it "purged session and operation tombstones reject old requests" $ withLab $ \c->do
      archiveSession c ctxA accountA (req 900 900 "purged session") `shouldReturn` Left SessionPurged
      archiveSession c ctxA accountA (req 901 901 "purged operation") `shouldReturn` Left SessionPurged
   it "injected receipt failure rolls back root, projection, counter; next request remains gapless" $ withLab $ \c->do
      beforeWindow<-pullWindow c ctxA accountA 0 Nothing 500 >>= expectRight
      let failing=req 999 999 "rollback target"
      failure<-try(archiveSession c ctxA accountA failing)::IO(Either SqlError(Either DomainError ArchiveResult));failure `shouldSatisfy` isLeftE
      loadOriginal c ctxA accountA (arSession failing) `shouldReturn` Right Nothing
      afterWindow<-pullWindow c ctxA accountA 0 Nothing 500 >>= expectRight;highWater afterWindow `shouldBe` highWater beforeWindow
      ok<-archiveSession c ctxA accountA (req 1000 1000 "after failure") >>= expectRight;receiptSequence(archiveReceipt ok) `shouldBe` highWater beforeWindow+1
   it "100 duplicate operations through ten simultaneous connections save exactly once" $ do
      let a=req 1110 1110 "duplicate concurrency"
      batches<-mapConcurrently (\_->withLab $ \c->replicateM 10 (archiveSession c ctxA accountA a >>= expectRight)) [1..10::Int]
      let rs=concat batches
      length(filter createdNew rs) `shouldBe` 1
      length(rs) `shouldBe` 100
      map archiveReceipt rs `shouldBe` replicate 100 (archiveReceipt(head rs))
   it "100 distinct IDs with identical text all append exactly once" $ do
      batches<-mapConcurrently (\k->withLab $ \c->mapM (\n->archiveSession c ctxA accountA (req n n "same exact content") >>= expectRight) [2000+10*k..2009+10*k]) [0..9::Int]
      length(filter createdNew(concat batches)) `shouldBe` 100
   it "commit-ordered window drains without gap; second account different count; frozen high-water" $ withLab $ \c->do
      first<-pullWindow c ctxA accountA 0 Nothing 13 >>= expectRight
      highWater first `shouldSatisfy` (>100);validateWindow first `shouldBe` True
      let drain w=if hasMore w then pullWindow c ctxA accountA (fromJust(nextPosition w)) (Just(highWater first)) 13 >>= expectRight >>= drain else pure w
      _<-archiveSession c ctxA accountA (req 4000 4000 "late event") >>= expectRight
      lastPage<-drain first;nextPosition lastPage `shouldBe` Just(highWater first)
      next<-pullWindow c ctxA accountA (highWater first) Nothing 13 >>= expectRight;length(changes next) `shouldBe` 1
      other<-pullWindow c ctxB accountB 0 Nothing 500 >>= expectRight;highWater other `shouldBe` 1
