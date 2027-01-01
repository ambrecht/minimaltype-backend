{-# LANGUAGE OverloadedStrings #-}

-- Ordered, marked disposable synthetic fixture: actual restricted owner
-- reads and stateless page serialization, not a public HTTP/runtime test.
module OriginalExitSpec (originalExitSpec) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (wait, withAsync)
import Control.Exception (bracket, bracket_)
import Control.Monad (forM_, unless, void, when)
import Core.Error
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as BL
import Data.Int (Int64)
import Data.Maybe (fromJust, isNothing)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Data.Time.Clock.POSIX (getPOSIXTime)
import Data.UUID (UUID)
import qualified Data.UUID as UUIDText
import Database.PostgreSQL.Simple
import GHC.Clock (getMonotonicTimeNSec)
import Infrastructure.DB.Archive (ArchiveResult (..), archiveSession)
import Infrastructure.DB.Transaction (LockMode (SharedRead), withAuthorizedAccount)
import Modules.Entitlements.Policy (Capability (ExportOwnArchive))
import Modules.Identity.Context
import Modules.Sync.AccountExportPostgreSQL (createAccountExport)
import Modules.Sync.Cursor
import Modules.Sync.Domain (SyncPage (..), Window (..))
import Modules.Sync.OriginalExit
import Modules.Sync.OriginalExitPostgreSQL
import Modules.Sync.PostgreSQL (pullChangesPage)
import Modules.Sync.Snapshot
import Modules.Sync.SnapshotPostgreSQL
import Modules.Writing.Domain (ArchiveReceipt (..))
import qualified ProductionArchiveLoadSpec as LoadLab
import ProductionEntryHttpSpec (withObservationFile)
import ProductionLabHarness
import System.Directory (removePathForcibly)
import System.IO (Handle, IOMode (WriteMode), withFile)
import System.Posix.Temp (mkdtemp)
import System.Process (callProcess)
import Test.Hspec hiding (after, before, context)
import Text.Printf (printf)

owner :: Int -> AccountId
owner n = fromJust (mkAccountId (T.pack (printf "00000000-0000-4000-8000-%012d" (300000 + n))))

bearer :: Int -> T.Text -> T.Text
bearer n lane = T.pack (show (hash (TE.encodeUtf8 ("original-exit-030-" <> lane <> "-" <> T.pack (show n))) :: Digest SHA256))

key :: CursorSecret
key = fromJust (mkCursorSecret (B.replicate 32 91))

smallLimits :: OriginalExitLimits
smallLimits = fromJust (mkOriginalExitLimits 7 1)

expectError :: DomainError -> IO (Either DomainError a) -> Expectation
expectError expected action =
  action >>= \result -> case result of
    Left actual -> actual `shouldBe` expected
    Right _ -> expectationFailure "unexpected successful original exit operation"

nextToken :: OriginalExitPage -> IO T.Text
nextToken page = case exitPageContinuation page of
  OriginalExitMore token -> pure token
  OriginalExitDone _ -> fail "expected original exit continuation"

seedOwners :: Connection -> IO ()
seedOwners admin = withTransaction admin $ do
  void (execute_ admin "INSERT INTO genesis.accounts(owner_id) SELECT ('00000000-0000-4000-8000-'||lpad((300000+n)::text,12,'0'))::uuid FROM generate_series(1,6) n")
  void (execute_ admin "INSERT INTO genesis.entitlements(owner_id,entitlement,valid_until) SELECT ('00000000-0000-4000-8000-'||lpad((300000+n)::text,12,'0'))::uuid,'cloud_sync',statement_timestamp()+CASE WHEN n=1 THEN interval '-1 day' ELSE interval '1 day' END FROM generate_series(1,6) n")
  void (execute_ admin "INSERT INTO genesis.prod_user_handles(owner_id,user_handle) SELECT ('00000000-0000-4000-8000-'||lpad((300000+n)::text,12,'0'))::uuid,sha256(convert_to('original-exit-030-handle-'||n,'UTF8')) FROM generate_series(1,6) n")
  void (execute_ admin "INSERT INTO genesis.prod_onboarding_grants(owner_id,grant_hash,issued_at,expires_at) SELECT ('00000000-0000-4000-8000-'||lpad((300000+n)::text,12,'0'))::uuid,sha256(convert_to('original-exit-030-grant-'||n,'UTF8')),statement_timestamp(),statement_timestamp()+interval '10 minutes' FROM generate_series(1,6) n")
  void (execute_ admin "SET LOCAL ROLE genesis_prod_identity_api")
  void (execute_ admin "DO $$ DECLARE n integer; own uuid; grant_digest bytea; challenge bytea; binding bytea; expected_handle bytea; credential bytea; BEGIN FOR n IN 1..6 LOOP own:=('00000000-0000-4000-8000-'||lpad((300000+n)::text,12,'0'))::uuid; grant_digest:=sha256(convert_to('original-exit-030-grant-'||n,'UTF8')); challenge:=sha256(convert_to('original-exit-030-onboard-'||n,'UTF8')); binding:=sha256(convert_to('original-exit-030-bind-'||n,'UTF8')); expected_handle:=sha256(convert_to('original-exit-030-handle-'||n,'UTF8')); credential:=sha256(convert_to('original-exit-030-credential-'||n,'UTF8')); IF NOT EXISTS(SELECT 1 FROM genesis.prod_issue_initial_onboarding_challenge(grant_digest,challenge,binding,1) x WHERE x.account_id=own AND x.user_handle=expected_handle) THEN RAISE EXCEPTION 'synthetic original exit onboarding issue'; END IF; IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_initial_onboarding(grant_digest,challenge,binding,1,expected_handle,credential,decode('abcd','hex'),-7,0,false,false,sha256(convert_to(encode(sha256(convert_to('original-exit-030-initial-'||n,'UTF8')),'hex'),'UTF8'))) x WHERE x.account_id=own) THEN RAISE EXCEPTION 'synthetic original exit onboarding complete'; END IF; challenge:=sha256(convert_to('original-exit-030-login-'||n,'UTF8')); binding:=sha256(convert_to('original-exit-030-login-bind-'||n,'UTF8')); IF NOT genesis.prod_issue_authentication_challenge(challenge,binding,1) THEN RAISE EXCEPTION 'synthetic original exit auth issue'; END IF; IF NOT EXISTS(SELECT 1 FROM genesis.prod_complete_verified_authentication(challenge,binding,1,credential,expected_handle,0,0,false,false,false,sha256(convert_to(encode(sha256(convert_to('original-exit-030-discoverable-'||n,'UTF8')),'hex'),'UTF8'))) x WHERE x.account_id=own) THEN RAISE EXCEPTION 'synthetic original exit auth complete'; END IF; END LOOP; END $$")
  void (execute_ admin "RESET ROLE")
  (query_ admin "SELECT count(*),count(DISTINCT token_hash) FROM genesis.prod_session_grants WHERE owner_id BETWEEN '00000000-0000-4000-8000-000000300001' AND '00000000-0000-4000-8000-000000300006'" :: IO [(Int64, Int64)]) `shouldReturn` [(12, 12)]

seedOriginals :: Connection -> IO ()
seedOriginals admin = withTransaction admin $ do
  -- Bulk synthetic immutable originals only; not a claim 50k actual upload
  -- operations. Sparse archive sequence, exact known independent bytes.
  (execute_ admin "INSERT INTO genesis.originals(owner_id,session_id,schema_version,started_at,completed_at,archived_at,original_utf8,utf16_units,archive_seq) VALUES ('00000000-0000-4000-8000-000000300001','00000000-0000-4000-8000-000000400000',1,NULL,'2026-12-29T13:24:00.123Z','2026-12-29T13:25:00.654321Z',convert_to(repeat(U&'\\0800',2000000),'UTF8'),2000000,1)") `shouldReturn` 1
  (execute_ admin "INSERT INTO genesis.originals(owner_id,session_id,schema_version,started_at,completed_at,archived_at,original_utf8,utf16_units,archive_seq) SELECT '00000000-0000-4000-8000-000000300001',('00000000-0000-4000-8000-'||lpad((400000+n)::text,12,'0'))::uuid,1,CASE WHEN n%2=0 THEN '2026-12-29T13:23:00.111Z'::timestamptz ELSE NULL END,'2026-12-29T13:24:00.123Z','2026-12-29T13:25:00.654321Z',convert_to(body,'UTF8')||decode('00','hex'),char_length(body)+2,2*n+1 FROM (SELECT n,'Original-'||n::text||' — é 文字 😀'||chr(13)||chr(10) AS body FROM generate_series(1,50105) n) t") `shouldReturn` 50105
  (execute_ admin "INSERT INTO genesis.session_state(owner_id,session_id,revision,title,tags) SELECT owner_id,session_id,1,'mutable-title',ARRAY['synthetic'] FROM genesis.originals WHERE owner_id='00000000-0000-4000-8000-000000300001'") `shouldReturn` 50106
  (execute_ admin "UPDATE genesis.accounts SET sync_seq=100214 WHERE owner_id='00000000-0000-4000-8000-000000300001'") `shouldReturn` 1
  -- Separate fault owners; no prior or large fixture original mutated.
  (execute_ admin "INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq) VALUES ('00000000-0000-4000-8000-000000300003','00000000-0000-4000-8000-000000490001',1,'2026-12-29T13:24:00Z',convert_to('missing-first','UTF8'),13,1),('00000000-0000-4000-8000-000000300003','00000000-0000-4000-8000-000000490002',1,'2026-12-29T13:24:00Z',convert_to('missing-last','UTF8'),12,3),('00000000-0000-4000-8000-000000300004','00000000-0000-4000-8000-000000490003',1,'2026-12-29T13:24:00Z',convert_to(repeat('x',300000),'UTF8'),300000,1),('00000000-0000-4000-8000-000000300005','00000000-0000-4000-8000-000000490004',1,'2026-12-29T13:24:00Z',convert_to(repeat('x',262144),'UTF8')||decode('e282','hex'),262145,1)") `shouldReturn` 4
  void (execute_ admin "INSERT INTO genesis.session_state(owner_id,session_id,revision) SELECT owner_id,session_id,1 FROM genesis.originals WHERE owner_id BETWEEN '00000000-0000-4000-8000-000000300003' AND '00000000-0000-4000-8000-000000300005'")
  void (execute_ admin "UPDATE genesis.accounts SET sync_seq=CASE WHEN owner_id='00000000-0000-4000-8000-000000300003' THEN 4 ELSE 1 END WHERE owner_id BETWEEN '00000000-0000-4000-8000-000000300003' AND '00000000-0000-4000-8000-000000300005'")

-- Independent DB descriptor/hash fingerprints (original SHA is generated
-- from stored exact bytes), excluding the deliberately injected fault owners.
bigFingerprint :: Connection -> IO [(Int64, T.Text)]
bigFingerprint admin = query_ admin "SELECT count(*),encode(sha256(convert_to(coalesce(jsonb_agg(jsonb_build_array(session_id,archive_seq,schema_version,octet_length(original_utf8),utf16_units,encode(original_sha256,'hex'),started_at,completed_at,archived_at) ORDER BY archive_seq),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.originals WHERE owner_id='00000000-0000-4000-8000-000000300001' AND archive_seq<=100214"

priorFingerprint :: Connection -> IO [(Int64, T.Text)]
priorFingerprint admin = query_ admin "SELECT count(*),encode(sha256(convert_to(coalesce(jsonb_agg(jsonb_build_array(owner_id,session_id,archive_seq,schema_version,octet_length(original_utf8),utf16_units,encode(original_sha256,'hex'),started_at,completed_at,archived_at) ORDER BY owner_id,archive_seq),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.originals WHERE owner_id NOT BETWEEN '00000000-0000-4000-8000-000000300001' AND '00000000-0000-4000-8000-000000300006'"

bigStateFingerprint :: Connection -> IO [(Int64, T.Text)]
bigStateFingerprint admin = query_ admin "SELECT count(*),encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(s) ORDER BY s.session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.session_state s JOIN genesis.originals o USING(owner_id,session_id) WHERE s.owner_id='00000000-0000-4000-8000-000000300001' AND o.archive_seq<=100214"

data PageStats = PageStats !Int !Int64 !Int64 !Int64 !Int !Int

writePages :: Handle -> Connection -> Connection -> AccountContext -> OriginalExitPage -> IO (PageStats, T.Text, Int64)
writePages output firstApp secondApp context initial = loop initial (PageStats 0 0 0 0 0 0)
  where
    loop page (PageStats count bytes maxRaw maxEncoded maxFragments maxRss) = do
      when (count >= 2000) (fail "synthetic original exit page progress deadline")
      rss <- LoadLab.rssKiB
      let raw = sum (map (fromIntegral . B.length . exitFragmentBytes) (exitPageFragments page))
          encoded = JSON.encode (originalExitPageValue page)
          size = BL.length encoded
          fragments = length (exitPageFragments page)
          next = PageStats (count + 1) (bytes + raw) (max maxRaw raw) (max maxEncoded size) (max maxFragments fragments) (max maxRss rss)
      raw `shouldSatisfy` (<= 256 * 1024)
      size `shouldSatisfy` (<= maximumOriginalExitEncodedBytes)
      fragments `shouldSatisfy` (<= 100)
      BL.hPut output encoded
      B.hPut output "\n"
      case exitPageContinuation page of
        OriginalExitDone receipt -> pure (next, receipt, exitPageCompletedCount page)
        OriginalExitMore token -> do
          -- Alternating independent restricted connections; each page uses
          -- an authorized transaction and clears owner context before reuse.
          let active = if even count then firstApp else secondApp
          nextPage <- readOriginalExitPage defaultOriginalExitLimits active context (accountId context) key (Just token) >>= expectRight
          gucCleared active
          loop nextPage next

verifyExport :: Connection -> Connection -> AccountContext -> String -> Double -> OriginalExitPage -> IO ()
verifyExport firstApp secondApp context kind initialMillis initial = withObservationFile $ \path -> do
  begun <- getMonotonicTimeNSec
  (PageStats pages bytes maxRaw maxEncoded maxFragments maxRss, receipt, completed) <- withFile path WriteMode $ \output -> writePages output firstApp secondApp context initial
  ended <- getMonotonicTimeNSec
  callProcess "python3" ["test/verify-original-exit.py", path, kind]
  verified <- getMonotonicTimeNSec
  now <- floor <$> getPOSIXTime
  case decodeOriginalExitCompletion key now receipt of
    Right claims -> do
      exitOwner claims `shouldBe` accountId context
      exitCompletedCount claims `shouldBe` completed
      originalExitComplete claims `shouldBe` True
      exitPartial claims == Nothing `shouldBe` True
    Left _ -> expectationFailure "invalid actual signed completion receipt"
  case decodeOriginalExitPage key now receipt of
    Left CursorExpired -> pure ()
    _ -> expectationFailure "completion accepted as continuation"
  decodeCursor key now receipt `shouldBe` Left CursorExpired
  decodeSnapshotPage key now receipt `shouldBe` Left CursorExpired
  expectError CursorExpired (readOriginalExitPage defaultOriginalExitLimits firstApp context (accountId context) key (Just receipt))
  LoadLab.emit "GENESIS_ORIGINAL_EXIT" $ JSON.object ["kind" JSON..= kind, "originals" JSON..= completed, "pages" JSON..= pages, "rawBytes" JSON..= bytes, "maximumPageRawBytes" JSON..= maxRaw, "maximumPageEncodedBytes" JSON..= maxEncoded, "maximumFragments" JSON..= maxFragments, "initialPageMs" JSON..= initialMillis, "continuationSerializationMs" JSON..= (fromIntegral (ended - begun) / 1e6 :: Double), "independentClientVerificationMs" JSON..= (fromIntegral (verified - ended) / 1e6 :: Double), "sampledProcessPeakRssKiB" JSON..= maxRss]

corruptToken :: T.Text -> T.Text
corruptToken token = case T.splitOn "." token of
  [version, payload, signature] -> case T.uncons signature of
    Just (ch, rest) -> T.intercalate "." [version, payload, T.cons (if ch == 'A' then 'B' else 'A') rest]
    Nothing -> token
  _ -> token

-- Actual fixed synthetic owner context, never a caller-selected identity.
contextFor :: Connection -> Int -> T.Text -> IO AccountContext
contextFor connection n lane = authenticateProduction connection (bearer n lane) >>= expectContext

originalExitSpec :: Spec
originalExitSpec = do
  originalExitClaimsSpec
  originalExitIntegrationSpec

originalExitIntegrationSpec :: Spec
originalExitIntegrationSpec = it "exports >50,105 immutable originals and a 6MB legal UTF-8 original through bounded independently verified pages without changing s1 or original bytes" $
  withSyntheticAdmin $ \admin -> do
    prior <- priorFingerprint admin
    seedOwners admin
    seedOriginals admin
    before <- bigFingerprint admin
    beforeState <- bigStateFingerprint admin
    (query_ admin "SELECT count(*) FROM pg_constraint WHERE conrelid='genesis.originals'::regclass AND contype='u' AND pg_get_constraintdef(oid)='UNIQUE (owner_id, archive_seq)'" :: IO [Only Int]) `shouldReturn` [Only 1]
    withRole "mt_context_prod_bearer" $ \auth -> withRole "mt_context_prod_app" $ \app -> withRole "mt_context_prod_app" $ \otherApp -> do
      forM_ [app, otherApp] $ \connection -> do
        void (execute_ connection "SET statement_timeout='4s'")
        void (execute_ connection "SET lock_timeout='1s'")
        void (execute_ connection "SET idle_in_transaction_session_timeout='5s'")
      bigInitial <- contextFor auth 1 "initial"
      bigOther <- contextFor auth 1 "discoverable"
      donor <- contextFor auth 2 "initial"
      missing <- contextFor auth 3 "initial"
      corrupt <- contextFor auth 4 "initial"
      invalid <- contextFor auth 5 "initial"
      empty <- contextFor auth 6 "initial"
      -- Old s1 still refuses >50k with no new manifest or partial result;
      -- expired paid entitlement never removes original export authority.
      expectError SnapshotTooLarge (exportSnapshotPageWithLimit maximumPageBytes app bigInitial (owner 1) key Nothing)
      (query admin "SELECT count(*) FROM genesis.sync_snapshots WHERE owner_id=?" (Only (accountUUID (owner 1))) :: IO [Only Int]) `shouldReturn` [Only 0]
      expectError CloudNotEntitled (archiveSession app bigInitial (owner 1) (request 499999 499999 "appended after frozen exit"))
      expectSqlState "42501" (withAuthorizedAccount app bigInitial (owner 1) ExportOwnArchive SharedRead (\connection _ _ -> execute_ connection "UPDATE genesis.originals SET original_utf8=decode('78','hex') WHERE FALSE"))
      gucCleared app
      initialBegin <- getMonotonicTimeNSec
      first <- readOriginalExitPage defaultOriginalExitLimits app bigInitial (owner 1) key Nothing >>= expectRight
      initialEnd <- getMonotonicTimeNSec
      exitPageTotalCount first `shouldBe` 50106
      exitPageHighWater first `shouldBe` 100214
      exitPageMaximumSequence first `shouldBe` 100211
      exitPageCompletedCount first `shouldBe` 0
      token <- nextToken first
      gucCleared app
      -- Actual donor with two real typed archive operations and positive live
      -- s1/delta/exit continuations (not invalid/expired false-positive tests).
      void (archiveSession otherApp donor (owner 2) (request 490010 490010 (T.replicate 4300 "a")) >>= expectRight)
      void (archiveSession otherApp donor (owner 2) (request 490011 490011 (T.replicate 4300 "b")) >>= expectRight)
      donorPage <- readOriginalExitPage smallLimits otherApp donor (owner 2) key Nothing >>= expectRight
      donorToken <- nextToken donorPage
      donorPositive <- readOriginalExitPage smallLimits otherApp donor (owner 2) key (Just donorToken) >>= expectRight
      expectError WrongAccount (readOriginalExitPage smallLimits otherApp donor (owner 1) key (Just token))
      expectError CursorExpired (readOriginalExitPage smallLimits otherApp donor (owner 2) key (Just token))
      donorAgain <- readOriginalExitPage smallLimits otherApp donor (owner 2) key (Just donorToken) >>= expectRight
      originalExitPageValue donorAgain `shouldBe` originalExitPageValue donorPositive
      old <- exportSnapshotPageWithLimit (14 * 1024) otherApp donor (owner 2) key Nothing >>= expectRight
      oldToken <- case recoveredContinuation old of MoreSnapshotPages value -> pure value; _ -> fail "expected live old snapshot continuation"
      void (exportSnapshotPageWithLimit (14 * 1024) otherApp donor (owner 2) key (Just oldToken) >>= expectRight)
      expectError CursorExpired (readOriginalExitPage smallLimits otherApp donor (owner 2) key (Just oldToken))
      expectError CursorExpired (exportSnapshotPageWithLimit (14 * 1024) otherApp donor (owner 2) key (Just donorToken))
      void (exportSnapshotPageWithLimit (14 * 1024) otherApp donor (owner 2) key (Just oldToken) >>= expectRight)
      delta <- pullChangesPage otherApp donor (owner 2) key Nothing 1 >>= expectRight
      hasMore (pageWindow delta) `shouldBe` True
      let deltaToken = pageNextCursor delta
      void (pullChangesPage otherApp donor (owner 2) key (Just deltaToken) 1 >>= expectRight)
      expectError CursorExpired (readOriginalExitPage smallLimits otherApp donor (owner 2) key (Just deltaToken))
      expectError CursorExpired (pullChangesPage otherApp donor (owner 2) key (Just donorToken) 1)
      void (pullChangesPage otherApp donor (owner 2) key (Just deltaToken) 1 >>= expectRight)
      expectError CursorExpired (readOriginalExitPage defaultOriginalExitLimits app bigInitial (owner 1) key (Just (corruptToken token)))
      -- Signed expired token with otherwise exact live partial descriptor.
      claims <- expectRight (decodeOriginalExitPage key 1 token)
      expired <- maybe (fail "invalid expired fixture claims") pure (mkOriginalExitClaims (exitOwner claims) (exitEpoch claims) (exitHighWater claims) (exitMaximumSequence claims) (exitTotalCount claims) (exitCompletedCount claims) (exitAfterSequence claims) (exitPartial claims) (exitChain claims) 1)
      expiredToken <- expectRight (encodeOriginalExitPage key expired)
      expectError CursorExpired (readOriginalExitPage defaultOriginalExitLimits app bigInitial (owner 1) key (Just expiredToken))
      -- A live continuation is stable before/after unrelated failures.
      positive <- readOriginalExitPage defaultOriginalExitLimits app bigInitial (owner 1) key (Just token) >>= expectRight
      repeated <- readOriginalExitPage defaultOriginalExitLimits otherApp bigOther (owner 1) key (Just token) >>= expectRight
      originalExitPageValue repeated `shouldBe` originalExitPageValue positive
      -- Legitimate append after first page; explicit synthetic entitlement
      -- toggle only, restore exact prior expiry and demonstrate exit remains.
      expiry <- query admin "SELECT valid_until FROM genesis.entitlements WHERE owner_id=? AND entitlement='cloud_sync'" (Only (accountUUID (owner 1))) :: IO [Only UTCTime]
      oldExpiry <- case expiry of [Only value] -> pure value; _ -> fail "missing synthetic expired entitlement"
      let setExpiry value = withTransaction admin $ do
            void (query admin "SELECT owner_id FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only (accountUUID (owner 1))) :: IO [Only UUID])
            void (execute admin "UPDATE genesis.entitlements SET valid_until=? WHERE owner_id=? AND entitlement='cloud_sync'" (value, accountUUID (owner 1)))
      withTransaction admin $ do
        void (query admin "SELECT owner_id FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only (accountUUID (owner 1))) :: IO [Only UUID])
        void (execute admin "UPDATE genesis.entitlements SET valid_until=clock_timestamp()+interval '1 day' WHERE owner_id=? AND entitlement='cloud_sync'" (Only (accountUUID (owner 1))))
      appended <- archiveSession otherApp bigOther (owner 1) (request 499999 499999 "appended after frozen exit") >>= expectRight
      receiptSequence (archiveReceipt appended) `shouldBe` 100215
      setExpiry oldExpiry
      -- Revoke initial exact bearer, stale context fails; live independent
      -- same-owner credential can continue (token conveys no authority).
      revokeProductionContext auth bigInitial `shouldReturn` True
      expectError InvalidCredential (readOriginalExitPage defaultOriginalExitLimits app bigInitial (owner 1) key (Just token))
      verifyExport app otherApp bigOther "frozen" (fromIntegral (initialEnd - initialBegin) / 1e6) first
      freshBegin <- getMonotonicTimeNSec
      fresh <- readOriginalExitPage defaultOriginalExitLimits app bigOther (owner 1) key Nothing >>= expectRight
      freshEnd <- getMonotonicTimeNSec
      exitPageTotalCount fresh `shouldBe` 50107
      exitPageHighWater fresh `shouldBe` 100215
      verifyExport app otherApp bigOther "fresh" (fromIntegral (freshEnd - freshBegin) / 1e6) fresh
      -- Full account artifact reuses this actual >50k retained fixture,
      -- expired paid entitlement, exact independent writer/owner context.
      withAccountArtifact $ \directory -> do
        artifactStart <- getMonotonicTimeNSec
        full <- createAccountExport directory app bigOther (owner 1) >>= expectRight
        artifactEnd <- getMonotonicTimeNSec
        callProcess "python3" ["test/verify-account-export.py", full, "large"]
        verifyEnd <- getMonotonicTimeNSec
        printf "GENESIS_ACCOUNT_EXPORT_PREP_MS=%.3f VERIFY_MS=%.3f\n" (fromIntegral (artifactEnd - artifactStart) / 1e6 :: Double) (fromIntegral (verifyEnd - artifactEnd) / 1e6 :: Double)
        expectError WrongAccount (createAccountExport directory app donor (owner 1))
      gucCleared app
      -- Real RR snapshot consistency: a guarded admin holds only the refine
      -- table lock; observer sees exact exporter blocked after its owner
      -- snapshot is established. During that wait, an independent actual
      -- typed append commits, then a synthetic metadata/refine/link fixture
      -- commits. The old artifact must exclude all, fresh include all.
      withAccountArtifact $ \directory -> withSyntheticAdmin $ \holder -> withSyntheticAdmin $ \observer -> do
        exporterPid <- observedPid app
        holderPid <- observedPid holder
        bracket_ (void (execute_ holder "BEGIN")) (void (execute_ holder "ROLLBACK")) $ do
          void (execute_ holder "LOCK TABLE genesis.refine_revisions IN ACCESS EXCLUSIVE MODE")
          withAsync (createAccountExport directory app donor (owner 2)) $ \exporter -> do
            awaitActualBlock observer exporterPid holderPid 400
            void (archiveSession otherApp donor (owner 2) (request 490012 490012 "after account snapshot") >>= expectRight)
            (execute_ holder "UPDATE genesis.session_state SET title='after-account-snapshot',revision=2,metadata_version=2,extensions=jsonb_build_object('fixture',true) WHERE owner_id='00000000-0000-4000-8000-000000300002' AND session_id='00000000-0000-4000-8000-000000490010'") `shouldReturn` 1
            (execute_ holder "INSERT INTO genesis.refine_revisions(owner_id,session_id,revision_id,parent_revision_id,body_utf8,utf16_units,created_at) VALUES ('00000000-0000-4000-8000-000000300002','00000000-0000-4000-8000-000000490010','00000000-0000-4000-8000-000000491001',NULL,convert_to('Refine — é 文字 😀','UTF8')||decode('00','hex'),char_length('Refine — é 文字 😀')+2,'2026-12-29T13:26:00.123456Z'),('00000000-0000-4000-8000-000000300002','00000000-0000-4000-8000-000000490010','00000000-0000-4000-8000-000000491002','00000000-0000-4000-8000-000000491001',decode('','hex'),0,'2026-12-29T13:27:00.654321Z')") `shouldReturn` 2
            (execute_ holder "INSERT INTO genesis.session_links(owner_id,source_id,target_id,kind) VALUES ('00000000-0000-4000-8000-000000300002','00000000-0000-4000-8000-000000490010','00000000-0000-4000-8000-000000490011','reflection')") `shouldReturn` 1
            void (execute_ holder "COMMIT")
            frozenFile <- wait exporter >>= expectRight
            callProcess "python3" ["test/verify-account-export.py", frozenFile, "frozen"]
        freshFile <- createAccountExport directory app donor (owner 2) >>= expectRight
        callProcess "python3" ["test/verify-account-export.py", freshFile, "fresh"]
      gucCleared app
      -- Separate live production bearer is revoked after the exporter has
      -- its RR snapshot but before it can finish. Fresh post-snapshot
      -- revalidation must deny any released artifact, not leak stale bytes.
      donorOther <- contextFor auth 2 "discoverable"
      withAccountArtifact $ \directory -> withSyntheticAdmin $ \holder -> withSyntheticAdmin $ \observer -> do
        exporterPid <- observedPid app
        holderPid <- observedPid holder
        bracket_ (void (execute_ holder "BEGIN")) (void (execute_ holder "ROLLBACK")) $ do
          void (execute_ holder "LOCK TABLE genesis.refine_revisions IN ACCESS EXCLUSIVE MODE")
          withAsync (createAccountExport directory app donorOther (owner 2)) $ \exporter -> do
            awaitActualBlock observer exporterPid holderPid 400
            revokeProductionContext auth donorOther `shouldReturn` True
            void (execute_ holder "COMMIT")
            expectError InvalidCredential (wait exporter)
      gucCleared app
      putStrLn "PASS complete private account artifact >50k, exact all categories, expired entitlement, frozen concurrent append/metadata/refine/link, fresh reread and actual mid-snapshot bearer revocation"
      -- Separate synthetic fault owners: removed already-read original must
      -- prevent final completion; changed active partial leaf must fail.
      missingFirst <- readOriginalExitPage (fromJust (mkOriginalExitLimits 1024 1)) app missing (owner 3) key Nothing >>= expectRight
      exitPageCompletedCount missingFirst `shouldBe` 1
      missingToken <- nextToken missingFirst
      (execute_ admin "DELETE FROM genesis.originals WHERE owner_id='00000000-0000-4000-8000-000000300003' AND archive_seq=1") `shouldReturn` 1
      expectError UnexpectedStorage (readOriginalExitPage defaultOriginalExitLimits app missing (owner 3) key (Just missingToken))
      corruptFirst <- readOriginalExitPage defaultOriginalExitLimits app corrupt (owner 4) key Nothing >>= expectRight
      corruptNext <- nextToken corruptFirst
      (execute_ admin "UPDATE genesis.originals SET original_utf8=convert_to(repeat('y',300000),'UTF8') WHERE owner_id='00000000-0000-4000-8000-000000300004' AND archive_seq=1") `shouldReturn` 1
      expectError UnexpectedStorage (readOriginalExitPage defaultOriginalExitLimits app corrupt (owner 4) key (Just corruptNext))
      expectError UnexpectedStorage (readOriginalExitPage defaultOriginalExitLimits app invalid (owner 5) key Nothing)
      -- Epoch change on separate donor invalidates old token, no new rights.
      void (execute admin "UPDATE genesis.accounts SET sync_epoch=gen_random_uuid() WHERE owner_id=?" (Only (accountUUID (owner 2))))
      expectError CursorExpired (readOriginalExitPage smallLimits otherApp donor (owner 2) key (Just donorToken))
      epochFresh <- readOriginalExitPage smallLimits otherApp donor (owner 2) key Nothing >>= expectRight
      exitPageEpoch epochFresh `shouldNotBe` exitPageEpoch donorPage
      emptyPage <- readOriginalExitPage defaultOriginalExitLimits app empty (owner 6) key Nothing >>= expectRight
      exitPageTotalCount emptyPage `shouldBe` 0
      unless (null (exitPageFragments emptyPage)) (expectationFailure "empty export returned fragment")
      case exitPageContinuation emptyPage of OriginalExitDone _ -> pure (); _ -> expectationFailure "empty exit did not complete"
      -- Actual PostgreSQL finite expanded years, astronomical year zero
      -- and BC mapping, exact microseconds. Direct guarded synthetic fixture,
      -- not an assertion JS Date/RFC3339 supports these values.
      (execute_ admin "INSERT INTO genesis.originals(owner_id,session_id,schema_version,started_at,completed_at,archived_at,original_utf8,utf16_units,archive_seq) VALUES ('00000000-0000-4000-8000-000000300006','00000000-0000-4000-8000-000000490020',1,'0002-01-02 03:04:05.123456+00 BC','0001-01-02 03:04:05.123456+00 BC','10000-01-02 03:04:05.123456+00',convert_to('expanded time one','UTF8'),17,1),('00000000-0000-4000-8000-000000300006','00000000-0000-4000-8000-000000490021',1,NULL,'294276-01-02 03:04:05.123456+00','294276-01-03 03:04:05.654321+00',convert_to('expanded time two','UTF8'),17,4)") `shouldReturn` 2
      (execute_ admin "UPDATE genesis.accounts SET sync_seq=5 WHERE owner_id='00000000-0000-4000-8000-000000300006'") `shouldReturn` 1
      -- Independent PostgreSQL formatting of exact stored finite values:
      -- guards fixture assumptions before the wire/client verification.
      (query_ admin "SELECT to_char(started_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS.US BC'),to_char(completed_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS.US BC'),to_char(archived_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS.US BC') FROM genesis.originals WHERE owner_id='00000000-0000-4000-8000-000000300006' ORDER BY archive_seq" :: IO [(Maybe T.Text, T.Text, T.Text)]) `shouldReturn` [(Just "0002-01-02 03:04:05.123456 BC", "0001-01-02 03:04:05.123456 BC", "10000-01-02 03:04:05.123456 AD"), (Nothing, "294276-01-02 03:04:05.123456 AD", "294276-01-03 03:04:05.654321 AD")]

      expandedBegin <- getMonotonicTimeNSec
      expanded <- readOriginalExitPage defaultOriginalExitLimits app empty (owner 6) key Nothing >>= expectRight
      expandedEnd <- getMonotonicTimeNSec
      verifyExport app otherApp empty "expanded-time" (fromIntegral (expandedEnd - expandedBegin) / 1e6) expanded
      -- Infinity is not a finite typed UTCTime original descriptor and must
      -- fail closed, not truncate or emit an invalid wire timestamp.
      (execute_ admin "INSERT INTO genesis.originals(owner_id,session_id,schema_version,completed_at,original_utf8,utf16_units,archive_seq) VALUES ('00000000-0000-4000-8000-000000300006','00000000-0000-4000-8000-000000490022',1,'infinity',convert_to('nonfinite','UTF8'),9,6)") `shouldReturn` 1
      (execute_ admin "UPDATE genesis.accounts SET sync_seq=6 WHERE owner_id='00000000-0000-4000-8000-000000300006'") `shouldReturn` 1
      expectError UnexpectedStorage (readOriginalExitPage defaultOriginalExitLimits app empty (owner 6) key Nothing)
      gucCleared app
      gucCleared otherApp
    bigFingerprint admin `shouldReturn` before
    bigStateFingerprint admin `shouldReturn` beforeState
    priorFingerprint admin `shouldReturn` prior
    (query admin "SELECT count(*) FROM genesis.originals WHERE owner_id=?" (Only (accountUUID (owner 1))) :: IO [Only Int]) `shouldReturn` [Only 50107]
    (query admin "SELECT count(*) FROM genesis.sync_snapshots WHERE owner_id=?" (Only (accountUUID (owner 1))) :: IO [Only Int]) `shouldReturn` [Only 0]
    putStrLn "PASS original-only exit >50k/6MB, old s1 safe refusal, frozen/fresh bytes, foreign/purpose/tamper/expired/revoked/epoch/missing/corruption negatives and retained hashes"

originalExitClaimsSpec :: Spec
originalExitClaimsSpec = it "rejects impossible original exit claims/limits and separates signed page/completion/delta/snapshot purposes" $ do
  let epoch = fromJust (UUIDText.fromText "00000000-0000-4000-8000-000000999999")
      digest = B.replicate 32 42
      mk high maxSeq total completed after partial = mkOriginalExitClaims (owner 1) epoch high maxSeq total completed after partial digest 1000
  isNothing (mkOriginalExitLimits 0 1) `shouldBe` True
  isNothing (mkOriginalExitLimits (256 * 1024 + 1) 1) `shouldBe` True
  isNothing (mkOriginalExitLimits 1 101) `shouldBe` True
  isNothing (mkOriginalExitPartial 1 0 digest) `shouldBe` True
  isNothing (mkOriginalExitPartial 1 6000000 digest) `shouldBe` True
  isNothing (mkOriginalExitPartial 1 1 (B.replicate 31 42)) `shouldBe` True
  isNothing (mk 10 11 2 0 0 Nothing) `shouldBe` True
  isNothing (mk 10 9 10 0 0 Nothing) `shouldBe` True
  isNothing (mk 10 9 2 1 0 Nothing) `shouldBe` True
  isNothing (mk 10 9 2 2 8 Nothing) `shouldBe` True
  isNothing (mk 10 9 2 1 8 (mkOriginalExitPartial 8 1 digest)) `shouldBe` True
  pendingClaims <- maybe (fail "valid sparse original exit claims") pure (mk 10 9 2 1 4 (mkOriginalExitPartial 9 1 digest))
  token <- expectRight (encodeOriginalExitPage key pendingClaims)
  case decodeOriginalExitPage key 999 token of
    Right decoded -> (decoded == pendingClaims) `shouldBe` True
    Left _ -> expectationFailure "live original exit page token failed"
  case decodeOriginalExitPage key 1000 token of Left CursorExpired -> pure (); _ -> expectationFailure "expiry accepted"
  case decodeOriginalExitCompletion key 999 token of Left CursorExpired -> pure (); _ -> expectationFailure "continuation accepted as completion"
  decodeCursor key 999 token `shouldBe` Left CursorExpired
  decodeSnapshotPage key 999 token `shouldBe` Left CursorExpired
  complete <- maybe (fail "valid original exit complete claims") pure (mk 10 9 2 2 9 Nothing)
  receipt <- expectRight (encodeOriginalExitCompletion key complete)
  case decodeOriginalExitCompletion key 999 receipt of Right decoded -> (decoded == complete) `shouldBe` True; _ -> expectationFailure "valid completion failed"
  case decodeOriginalExitPage key 999 receipt of Left CursorExpired -> pure (); _ -> expectationFailure "completion accepted as page"

withAccountArtifact :: (FilePath -> IO a) -> IO a
withAccountArtifact = bracket (mkdtemp "/tmp/mt-account-export-lab.XXXXXX") removePathForcibly

observedPid :: Connection -> IO Int
observedPid connection = do
  rows <- query_ connection "SELECT pg_backend_pid()" :: IO [Only Int]
  case rows of
    [Only pid] -> pure pid
    _ -> fail "synthetic backend pid missing"

awaitActualBlock :: Connection -> Int -> Int -> Int -> IO ()
awaitActualBlock observer blocked blocker remaining = do
  rows <- query observer "SELECT EXISTS(SELECT 1 FROM pg_stat_activity WHERE pid=? AND datname=current_database() AND usename='mt_context_prod_app' AND wait_event_type='Lock' AND ?=ANY(pg_blocking_pids(pid)))" (blocked, blocker) :: IO [Only Bool]
  unless (rows == [Only True]) $
    if remaining <= 0
      then fail "actual account export lock witness missing"
      else threadDelay 1000 >> awaitActualBlock observer blocked blocker (remaining - 1)
