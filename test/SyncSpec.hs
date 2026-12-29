{-# LANGUAGE OverloadedStrings #-}

module SyncSpec (syncCursorSpec) where

import Core.Error
import Core.Types
import qualified Data.ByteString as B
import Data.Int (Int64)
import Data.Maybe (fromJust)
import qualified Data.Text as T
import qualified Data.UUID as UUID
import Modules.Sync.Cursor
import Modules.Sync.Domain
import Test.Hspec hiding (after)
import Test.Hspec.QuickCheck (prop)
import qualified Test.QuickCheck as QC

syncCursorSpec :: Spec
syncCursorSpec = describe "Typed sync events and signed cursors" $ do
  it "accepts only positive revisions and correctly scoped revision identifiers" $ do
    let row kind revisionId revision = decodeStoredChange 1 epoch kind revisionId revision
    fmap changeEvent (row "archived" Nothing 1) `shouldBe` Right Archived
    mapM_ (\kind -> row kind Nothing 2 `shouldSatisfy` isValid) ["metadata", "trashed", "restored", "linked", "purged"]
    row "refined" (Just epoch) 2 `shouldSatisfy` isValid
    mapM_
      (\(kind, identifier, revision) -> row kind identifier revision `shouldBe` Left UnexpectedStorage)
      [ ("archived", Nothing, 2),
        ("archived", Nothing, 0),
        ("refined", Nothing, 1),
        ("metadata", Just epoch, 1),
        ("unknown", Nothing, 1),
        ("trashed", Nothing, -1)
      ]
  it "rejects short keys and impossible cursor positions" $ do
    case mkCursorSecret (B.replicate 31 1) of
      Nothing -> pure ()
      Just _ -> expectationFailure "short key accepted"
    mkCursorClaims owner epoch (-1) Nothing 20 `shouldBe` Nothing
    mkCursorClaims owner epoch 3 (Just 3) 20 `shouldBe` Nothing
    mkCursorClaims owner epoch 3 (Just 2) 20 `shouldBe` Nothing
    mkCursorClaims owner epoch 0 Nothing 0 `shouldBe` Nothing
  it "rejects changes, unknown versions, oversized tokens, expired tokens and replaced keys" $ do
    let claims = fromJust (mkCursorClaims owner epoch 3 (Just 5) 100)
        token = encodeCursor secret claims
        changed = T.init token <> if T.last token == 'A' then "B" else "A"
        wrongKey = fromJust (mkCursorSecret (B.replicate 32 30))
    decodeCursor secret 99 token `shouldBe` Right claims
    mapM_
      (\candidate -> decodeCursor secret 99 candidate `shouldBe` Left CursorExpired)
      [changed, "v2" <> T.drop 2 token, token <> "=", T.replicate 2049 "x", ""]
    decodeCursor secret 100 token `shouldBe` Left CursorExpired
    decodeCursor wrongKey 99 token `shouldBe` Left CursorExpired
  prop "roundtrips canonical positions and frozen bounds without numeric truncation" $ \(QC.NonNegative position) (QC.Positive delta) ->
    let after = position :: Int64
        distance = delta :: Int64
        frozen = if distance <= maxBound - after then Just (after + distance) else Nothing
        claims = fromJust (mkCursorClaims owner epoch after frozen maxBound)
     in decodeCursor secret 0 (encodeCursor secret claims) == Right claims
  it "roundtrips the highest signed sequence without overflow" $ do
    let claims = fromJust (mkCursorClaims owner epoch maxBound Nothing maxBound)
    decodeCursor secret 0 (encodeCursor secret claims) `shouldBe` Right claims
  it "snapshot continuation is signed, purpose-separated and expires" $ do
    let claims = fromJust (mkSnapshotPageClaims owner epoch epoch 100 200)
        token = encodeSnapshotPage secret claims
        deltaClaims = fromJust (mkCursorClaims owner epoch 100 Nothing 200)
        replacement = T.init token <> if T.last token == 'A' then "B" else "A"
    decodeSnapshotPage secret 199 token `shouldBe` Right claims
    decodeSnapshotPage secret 200 token `shouldBe` Left CursorExpired
    decodeSnapshotPage secret 199 replacement `shouldBe` Left CursorExpired
    decodeCursor secret 199 token `shouldBe` Left CursorExpired
    decodeSnapshotPage secret 199 (encodeCursor secret deltaClaims) `shouldBe` Left CursorExpired
    mkSnapshotPageClaims owner epoch epoch 50001 100 `shouldBe` Nothing
  where
    isValid (Right _) = True
    isValid (Left _) = False
    owner = fromJust (mkAccountId "fba009a3-bdc3-4675-8217-61c259bca6ee")
    epoch = fromJust (UUID.fromText "fba009a3-bdc3-4675-8217-61c259bca6ef")
    secret = fromJust (mkCursorSecret (B.replicate 32 29))
