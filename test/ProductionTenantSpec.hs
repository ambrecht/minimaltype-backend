{-# LANGUAGE OverloadedStrings #-}

-- Production-provenance synthetic owner isolation, not concurrent capacity
-- or WebAuthn/device acceptance. Actual DB and typed application operations.
module ProductionTenantSpec (productionTenantSpec) where

import Control.Monad (forM, forM_, unless)
import Core.Error
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.ByteString as B
import Data.Int (Int64)
import Data.Maybe (fromJust)
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.UUID (UUID)
import Database.PostgreSQL.Simple
import Infrastructure.DB.Archive
import Modules.Identity.Context
import Modules.Sync.Cursor (CursorSecret, mkCursorSecret)
import Modules.Sync.Domain
import Modules.Sync.PostgreSQL (pullChangesPage)
import Modules.Sync.Snapshot
import Modules.Sync.SnapshotPostgreSQL (recoverSnapshotPageWithLimit)
import Modules.Writing.Contract.V1 (requestFingerprint)
import Modules.Writing.Domain
import Modules.Writing.ReadModel
import ProductionLabHarness
import Test.Hspec
import Text.Printf (printf)

data Tenant = Tenant
  { tenantNumber :: Int,
    tenantOwner :: AccountId,
    writerContext :: AccountContext,
    readerContext :: AccountContext,
    sharedRequest :: ArchiveRequest,
    uniqueRequest :: ArchiveRequest,
    laterRequest :: ArchiveRequest
  }

-- Deliberately do not derive Show: signed token values are never logged.
data FrozenTenant = FrozenTenant
  { frozenTenant :: Tenant,
    deltaToken :: T.Text,
    snapshotToken :: T.Text,
    snapshotId :: UUID
  }

fixtureNumbers :: [Int]
fixtureNumbers = [1 .. 100]

tenantAccount :: Int -> AccountId
tenantAccount n = fromJust (mkAccountId (T.pack (printf "00000000-0000-4000-8000-%012d" (200000 + n))))

-- Deterministic isolated fixture token matching SQL; no entropy claim.
syntheticToken :: T.Text -> Int -> T.Text
syntheticToken lane n =
  T.pack (show (hash (TE.encodeUtf8 ("typed-tenant-020-" <> lane <> "-" <> T.pack (show n))) :: Digest SHA256))

syntheticText :: Int -> T.Text -> T.Text
syntheticText n label =
  "Synthetic owner "
    <> T.pack (show n)
    <> " "
    <> label
    <> " — e\x0301 文字 😀\r\n\0"
    <> T.replicate 4300 "x"

cursorSecret :: CursorSecret
cursorSecret = fromJust (mkCursorSecret (B.replicate 32 41))

snapshotBudget :: Int64
snapshotBudget = 14 * 1024

loadTenant :: Connection -> Connection -> Int -> IO Tenant
loadTenant initialBearer independentBearer n = do
  writer <- authenticateProduction initialBearer (syntheticToken "initial" n) >>= expectContext
  reader <- authenticateProduction independentBearer (syntheticToken "discoverable" n) >>= expectContext
  let owner = tenantAccount n
  accountId writer `shouldBe` owner
  accountId reader `shouldBe` owner
  pure
    ( Tenant
        n
        owner
        writer
        reader
        (request 200000 200000 (syntheticText n "shared identifier"))
        (request (210000 + n) (210000 + n) (syntheticText n "unique donor"))
        (request (220000 + n) (220000 + n) (syntheticText n "later original"))
    )

expectRejected :: DomainError -> IO (Either DomainError a) -> Expectation
expectRejected expected action = do
  outcome <- action
  case outcome of
    Left actual -> actual `shouldBe` expected
    Right _ -> expectationFailure "unexpected successful scoped operation"

assertOriginal :: Connection -> Tenant -> ArchiveRequest -> Expectation
assertOriginal app tenant archived =
  loadOriginal app (readerContext tenant) (tenantOwner tenant) (arSession archived)
    `shouldReturn` Right (Just (originalBytes (arOriginal archived)))

assertReceipt :: Tenant -> ArchiveRequest -> Int64 -> ArchiveReceipt -> Expectation
assertReceipt tenant archived seqNo receipt =
  receipt
    `shouldBe` ArchiveReceipt
      (tenantOwner tenant)
      (arSession archived)
      (arOperation archived)
      (originalDigest (arOriginal archived))
      (arCompleted archived)
      seqNo

writeAndReplay :: Connection -> Connection -> Tenant -> ArchiveRequest -> Int64 -> IO ()
writeAndReplay writerApp readerApp tenant archived seqNo = do
  result <- archiveSession writerApp (writerContext tenant) (tenantOwner tenant) archived >>= expectRight
  createdNew result `shouldBe` True
  assertReceipt tenant archived seqNo (archiveReceipt result)
  replayed <- archiveSession readerApp (readerContext tenant) (tenantOwner tenant) archived >>= expectRight
  createdNew replayed `shouldBe` False
  archiveReceipt replayed `shouldBe` archiveReceipt result
  assertOriginal readerApp tenant archived
  gucCleared writerApp
  gucCleared readerApp

assertDelta :: Tenant -> Int64 -> Int64 -> Bool -> [ArchiveRequest] -> SyncPage -> Expectation
assertDelta tenant afterSeq upper more archived page = do
  pageAccount page `shouldBe` tenantOwner tenant
  pageWindow page
    `shouldBe` Window afterSeq upper (zipWith (\seqNo req -> Change seqNo (arSession req) Archived) [afterSeq + 1 ..] archived) more

assertSnapshot :: Tenant -> Int64 -> [ArchiveRequest] -> SnapshotPage -> Expectation
assertSnapshot tenant high archived page = do
  recoveredAccount page `shouldBe` tenantOwner tenant
  recoveredHighWater page `shouldBe` high
  let actual = map (\s -> (archivedAccount s, archivedSession s, originalBytes (archivedOriginal s), originalDigest (archivedOriginal s))) (recoveredSessions page)
      expected = map (\r -> (tenantOwner tenant, arSession r, originalBytes (arOriginal r), originalDigest (arOriginal r))) archived
  actual `shouldBe` expected

firstSnapshotToken :: SnapshotPage -> IO T.Text
firstSnapshotToken page = case recoveredContinuation page of
  MoreSnapshotPages presented -> pure presented
  SnapshotComplete _ -> expectationFailure "expected bounded snapshot continuation" >> fail "snapshot continuation absent"

completedSnapshotToken :: SnapshotPage -> IO T.Text
completedSnapshotToken page = case recoveredContinuation page of
  SnapshotComplete resume -> pure resume
  MoreSnapshotPages _ -> expectationFailure "expected complete frozen snapshot" >> fail "snapshot not complete"

freezeTenant :: Connection -> Connection -> Tenant -> IO FrozenTenant
freezeTenant writerApp readerApp tenant = do
  writeAndReplay writerApp readerApp tenant (sharedRequest tenant) 1
  writeAndReplay writerApp readerApp tenant (uniqueRequest tenant) 2
  let owner = tenantOwner tenant
  delta <- pullChangesPage readerApp (readerContext tenant) owner cursorSecret Nothing 1 >>= expectRight
  assertDelta tenant 0 2 True [sharedRequest tenant] delta
  snapshot <- recoverSnapshotPageWithLimit snapshotBudget readerApp (readerContext tenant) owner cursorSecret Nothing >>= expectRight
  assertSnapshot tenant 2 [sharedRequest tenant] snapshot
  nextSnapshot <- firstSnapshotToken snapshot
  writeAndReplay writerApp readerApp tenant (laterRequest tenant) 3
  pure (FrozenTenant tenant (pageNextCursor delta) nextSnapshot (recoveredSnapshot snapshot))

-- A donor is proven live before AND after foreign use. Both frozen windows
-- still contain exactly two originals even after the third was appended.
verifyLiveDonor :: Connection -> FrozenTenant -> IO ()
verifyLiveDonor app donor = do
  let tenant = frozenTenant donor
      owner = tenantOwner tenant
      reader = readerContext tenant
  delta <- pullChangesPage app reader owner cursorSecret (Just (deltaToken donor)) 1 >>= expectRight
  assertDelta tenant 1 2 False [uniqueRequest tenant] delta
  afterDelta <- pullChangesPage app reader owner cursorSecret (Just (pageNextCursor delta)) 1 >>= expectRight
  assertDelta tenant 2 3 False [laterRequest tenant] afterDelta
  snapshot <- recoverSnapshotPageWithLimit snapshotBudget app reader owner cursorSecret (Just (snapshotToken donor)) >>= expectRight
  recoveredSnapshot snapshot `shouldBe` snapshotId donor
  assertSnapshot tenant 2 [uniqueRequest tenant] snapshot
  resume <- completedSnapshotToken snapshot
  afterSnapshot <- pullChangesPage app reader owner cursorSecret (Just resume) 1 >>= expectRight
  assertDelta tenant 2 3 False [laterRequest tenant] afterSnapshot
  gucCleared app

-- Change a signature byte, not an unused base64 tail bit. No token in logs.
tamper :: T.Text -> T.Text
tamper value =
  let (prefix, signature) = T.breakOnEnd "." value
   in case T.uncons signature of
        Just (first, rest) -> prefix <> T.cons (if first == 'A' then 'B' else 'A') rest
        Nothing -> error "invalid synthetic signed cursor fixture"

verifyCrossScope :: Connection -> Connection -> FrozenTenant -> FrozenTenant -> IO ()
verifyCrossScope writerApp readerApp acting victim = do
  let tenant = frozenTenant acting
      foreignTenant = frozenTenant victim
      owner = tenantOwner tenant
      foreignOwner = tenantOwner foreignTenant
      writer = writerContext tenant
      reader = readerContext tenant
      foreignOriginal = uniqueRequest foreignTenant
  verifyLiveDonor readerApp victim
  -- Five genuine cross-scope probes. Shared IDs are deliberately legal per
  -- owner; a foreign unique original is absent under the acting owner.
  expectRejected WrongAccount (archiveSession writerApp writer foreignOwner foreignOriginal)
  expectRejected WrongAccount (loadOriginal readerApp reader foreignOwner (arSession foreignOriginal))
  loadOriginal readerApp reader owner (arSession foreignOriginal) `shouldReturn` Right Nothing
  expectRejected CursorExpired (pullChangesPage readerApp reader owner cursorSecret (Just (deltaToken victim)) 1)
  expectRejected CursorExpired (recoverSnapshotPageWithLimit snapshotBudget readerApp reader owner cursorSecret (Just (snapshotToken victim)))
  -- Five protocol/conflict probes, separate from authorization.
  expectRejected OperationConflict (archiveSession writerApp writer owner (sharedRequest foreignTenant))
  expectRejected CursorExpired (pullChangesPage readerApp reader owner cursorSecret (Just (snapshotToken acting)) 1)
  expectRejected CursorExpired (recoverSnapshotPageWithLimit snapshotBudget readerApp reader owner cursorSecret (Just (deltaToken acting)))
  expectRejected CursorExpired (pullChangesPage readerApp reader owner cursorSecret (Just (tamper (deltaToken acting))) 1)
  expectRejected CursorExpired (recoverSnapshotPageWithLimit snapshotBudget readerApp reader owner cursorSecret (Just (tamper (snapshotToken acting))))
  gucCleared writerApp
  gucCleared readerApp
  verifyLiveDonor readerApp victim
  verifyLiveDonor readerApp acting

verifyRollbackAndReuse :: Connection -> FrozenTenant -> FrozenTenant -> IO ()
verifyRollbackAndReuse app acting nextOwner = do
  let tenant = frozenTenant acting
      failed = request (230000 + tenantNumber tenant) 999 "isolated synthetic receipt rollback"
  expectSqlState "P0001" (archiveSession app (writerContext tenant) (tenantOwner tenant) failed)
  gucCleared app
  loadOriginal app (readerContext tenant) (tenantOwner tenant) (arSession failed) `shouldReturn` Right Nothing
  assertOriginal app (frozenTenant nextOwner) (laterRequest (frozenTenant nextOwner))
  gucCleared app

-- Independent admin evidence, strictly scoped to the guarded synthetic
-- tenant range. Exact per-owner row counts and joined receipt/change IDs,
-- original bytes and independently checked stored digest/fingerprint.
verifyStoredTenant :: Connection -> Tenant -> IO ()
verifyStoredTenant admin tenant = do
  let owner = accountUUID (tenantOwner tenant)
      archived = [sharedRequest tenant, uniqueRequest tenant, laterRequest tenant]
  counts <- query admin "SELECT sync_seq,(SELECT count(*) FROM genesis.originals WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.operation_receipts WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.changes WHERE owner_id=a.owner_id) FROM genesis.accounts a WHERE owner_id=?" (Only owner) :: IO [(Int64, Int64, Int64, Int64)]
  counts `shouldBe` [(3, 3, 3, 3)]
  rows <- query admin "SELECT o.session_id,r.operation_id,o.original_utf8,encode(o.original_sha256,'hex'),r.request_sha256,o.archive_seq,c.seq FROM genesis.originals o JOIN genesis.operation_receipts r USING(owner_id,session_id) JOIN genesis.changes c USING(owner_id,session_id) WHERE o.owner_id=? ORDER BY o.archive_seq" (Only owner) :: IO [(UUID, UUID, B.ByteString, T.Text, B.ByteString, Int64, Int64)]
  let expected = zipWith (\seqNo req -> (sessionUUID (arSession req), operationUUID (arOperation req), originalBytes (arOriginal req), originalDigest (arOriginal req), requestFingerprint req, seqNo, seqNo)) [1 ..] archived
  rows `shouldBe` expected
  retainedReceipts <- query admin "SELECT r.operation_id,r.change_seq,r.kind,c.kind,c.resource_revision, r.receipt = jsonb_build_object('accountId',r.owner_id::text,'sessionId',r.session_id::text,'operationId',r.operation_id::text,'schemaVersion',1,'textSha256',encode(o.original_sha256,'hex'),'completedAt',to_char(o.completed_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.MS\"Z\"'),'originalRevision','1','changeSequence',r.change_seq::text,'result','archived') FROM genesis.operation_receipts r JOIN genesis.originals o USING(owner_id,session_id) JOIN genesis.changes c USING(owner_id,session_id) WHERE r.owner_id=? ORDER BY r.change_seq" (Only owner) :: IO [(UUID, Int64, T.Text, T.Text, Int64, Bool)]
  retainedReceipts `shouldBe` zipWith (\seqNo req -> (operationUUID (arOperation req), seqNo, "archive", "archived", 1, True)) [1 ..] archived

-- No private content leaves the database: compare SHA-256 of exact canonical
-- sorted synthetic non-020 row state before and after the entire matrix.
retainedFixtureFingerprint :: Connection -> IO [[Only T.Text]]
retainedFixtureFingerprint admin =
  traverse
    (query_ admin)
    [ "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.accounts t WHERE owner_id NOT BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.originals t WHERE owner_id NOT BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,session_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.session_state t WHERE owner_id NOT BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,operation_id),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.operation_receipts t WHERE owner_id NOT BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY owner_id,seq),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.changes t WHERE owner_id NOT BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.auth_sessions t WHERE owner_id NOT BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.prod_session_grants t WHERE owner_id NOT BETWEEN '00000000-0000-4000-8000-000000200001' AND '00000000-0000-4000-8000-000000200100'",
      "SELECT encode(sha256(convert_to(coalesce(jsonb_agg(to_jsonb(t) ORDER BY token_hash),'[]'::jsonb)::text,'UTF8')),'hex') FROM genesis.alpha_session_grants t"
    ]

productionTenantSpec :: Spec
productionTenantSpec =
  it "isolates 100 distinct production-provenance owners through typed archive and frozen sync windows" $
    withRole "mt_context_prod_bearer" $ \initialBearer ->
      withRole "mt_context_prod_bearer" $ \independentBearer ->
        withRole "mt_context_prod_app" $ \writerApp ->
          withRole "mt_context_prod_app" $ \readerApp ->
            withSyntheticAdmin $ \admin -> do
              retainedBefore <- retainedFixtureFingerprint admin
              tenants <- forM fixtureNumbers (loadTenant initialBearer independentBearer)
              unless (Set.size (Set.fromList (map tenantOwner tenants)) == 100) (fail "synthetic owner cardinality")
              frozen <- forM tenants (freezeTenant writerApp readerApp)
              -- Ensure all 100 independently minted donor tokens differ;
              -- never print token contents in a failed assertion.
              Set.size (Set.fromList (map deltaToken frozen)) `shouldBe` 100
              Set.size (Set.fromList (map snapshotToken frozen)) `shouldBe` 100
              let ring = zip frozen (drop 1 frozen ++ take 1 frozen)
              forM_ ring $ \(acting, victim) -> do
                verifyCrossScope writerApp readerApp acting victim
                verifyRollbackAndReuse writerApp acting victim
              forM_ tenants (verifyStoredTenant admin)
              retainedFixtureFingerprint admin >>= (`shouldBe` retainedBefore)
              putStrLn "PASS independent persisted receipt JSON/change semantics and exact non-020 synthetic row fingerprints unchanged"
              putStrLn "PASS production-provenance tenant matrix: 100 distinct owners, 200 independently issued bearer sessions, 300 exact originals/receipts/changes, 500 cross-scope + 500 conflict/protocol probes, 100 live delta and 100 live snapshot donors before/after rejection, 100 actual rollback/reuse probes; sequential synthetic test, not concurrent capacity or WebAuthn/device proof"
