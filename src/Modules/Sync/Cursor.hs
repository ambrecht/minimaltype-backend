{-# LANGUAGE OverloadedStrings #-}

module Modules.Sync.Cursor
  ( CursorSecret,
    mkCursorSecret,
    CursorClaims,
    cursorAccount,
    cursorEpoch,
    cursorAfter,
    cursorHighWater,
    cursorExpires,
    mkCursorClaims,
    encodeCursor,
    decodeCursor,
    SnapshotPageClaims,
    snapshotOwner,
    snapshotEpoch,
    snapshotIdentity,
    snapshotOrdinal,
    snapshotExpires,
    mkSnapshotPageClaims,
    encodeSnapshotPage,
    decodeSnapshotPage,
    OriginalExitPartial,
    exitPartialSequence,
    exitPartialOffset,
    exitPartialLeaf,
    mkOriginalExitPartial,
    OriginalExitClaims,
    exitOwner,
    exitEpoch,
    exitHighWater,
    exitMaximumSequence,
    exitTotalCount,
    exitCompletedCount,
    exitAfterSequence,
    exitPartial,
    exitChain,
    exitExpires,
    mkOriginalExitClaims,
    originalExitComplete,
    encodeOriginalExitPage,
    decodeOriginalExitPage,
    encodeOriginalExitCompletion,
    decodeOriginalExitCompletion,
  )
where

import Core.Error
import Core.Types
import Crypto.Hash (SHA256)
import Crypto.MAC.HMAC (HMAC, hmac)
import qualified Data.ByteArray as BA
import Data.ByteArray.Encoding (Base (Base64URLUnpadded), convertFromBase, convertToBase)
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Text.Read (readMaybe)

-- Independent service key, never a bearer, rate limit key or log field.
newtype CursorSecret = CursorSecret B.ByteString

mkCursorSecret :: B.ByteString -> Maybe CursorSecret
mkCursorSecret key
  | B.length key >= 32 = Just (CursorSecret key)
  | otherwise = Nothing

data CursorClaims = CursorClaims
  { cursorAccount :: AccountId,
    cursorEpoch :: UUID,
    cursorAfter :: Int64,
    cursorHighWater :: Maybe Int64,
    cursorExpires :: Int64
  }
  deriving (Eq, Show)

mkCursorClaims :: AccountId -> UUID -> Int64 -> Maybe Int64 -> Int64 -> Maybe CursorClaims
mkCursorClaims owner epoch position frozen expiration
  | position < 0 || expiration <= 0 = Nothing
  | maybe False (<= position) frozen = Nothing
  | otherwise = Just (CursorClaims owner epoch position frozen expiration)

encodeCursor :: CursorSecret -> CursorClaims -> T.Text
encodeCursor key claims =
  encodeSigned key "v1" "minimaltype.sync.cursor.v1\0" payload
  where
    payload =
      TE.encodeUtf8
        ( T.intercalate
            "|"
            [ UUID.toText (accountUUID (cursorAccount claims)),
              UUID.toText (cursorEpoch claims),
              decimal (cursorAfter claims),
              maybe "-" decimal (cursorHighWater claims),
              decimal (cursorExpires claims)
            ]
        )

decodeCursor :: CursorSecret -> Int64 -> T.Text -> Either DomainError CursorClaims
decodeCursor key now token = maybe (Left CursorExpired) Right $ do
  payload <- decodeSigned key "v1" "minimaltype.sync.cursor.v1\0" token
  fields <- either (const Nothing) (Just . T.splitOn "|") (TE.decodeUtf8' payload)
  claims <- case fields of
    [ownerText, epochText, positionText, highWaterText, expiresText] -> do
      owner <- mkAccountId ownerText
      epoch <- UUID.fromText epochText
      if UUID.toText (accountUUID owner) == ownerText && UUID.toText epoch == epochText
        then Just ()
        else Nothing
      position <- parseDecimal positionText
      frozen <- if highWaterText == "-" then Just Nothing else Just <$> parseDecimal highWaterText
      expiration <- parseDecimal expiresText
      mkCursorClaims owner epoch position frozen expiration
    _ -> Nothing
  if cursorExpires claims > now then Just claims else Nothing

-- Snapshot continuation is purpose-bound and cannot be substituted for a
-- delta cursor, even when both refer to the same owner and epoch.
data SnapshotPageClaims = SnapshotPageClaims
  { snapshotOwner :: AccountId,
    snapshotEpoch :: UUID,
    snapshotIdentity :: UUID,
    snapshotOrdinal :: Int64,
    snapshotExpires :: Int64
  }
  deriving (Eq, Show)

mkSnapshotPageClaims :: AccountId -> UUID -> UUID -> Int64 -> Int64 -> Maybe SnapshotPageClaims
mkSnapshotPageClaims owner epoch identifier ordinal expires
  | ordinal <= 0 || ordinal > 50000 || expires <= 0 = Nothing
  | otherwise = Just (SnapshotPageClaims owner epoch identifier ordinal expires)

encodeSnapshotPage :: CursorSecret -> SnapshotPageClaims -> T.Text
encodeSnapshotPage key claims =
  encodeSigned
    key
    "s1"
    "minimaltype.sync.snapshot.v1\0"
    ( TE.encodeUtf8
        ( T.intercalate
            "|"
            [ UUID.toText (accountUUID (snapshotOwner claims)),
              UUID.toText (snapshotEpoch claims),
              UUID.toText (snapshotIdentity claims),
              decimal (snapshotOrdinal claims),
              decimal (snapshotExpires claims)
            ]
        )
    )

decodeSnapshotPage :: CursorSecret -> Int64 -> T.Text -> Either DomainError SnapshotPageClaims
decodeSnapshotPage key now token = maybe (Left CursorExpired) Right $ do
  payload <- decodeSigned key "s1" "minimaltype.sync.snapshot.v1\0" token
  fields <- either (const Nothing) (Just . T.splitOn "|") (TE.decodeUtf8' payload)
  claims <- case fields of
    [ownerText, epochText, identifierText, ordinalText, expiresText] -> do
      owner <- mkAccountId ownerText
      epoch <- canonicalUuid epochText
      identifier <- canonicalUuid identifierText
      if UUID.toText (accountUUID owner) == ownerText then Just () else Nothing
      ordinal <- parseDecimal ordinalText
      expires <- parseDecimal expiresText
      mkSnapshotPageClaims owner epoch identifier ordinal expires
    _ -> Nothing
  if snapshotExpires claims > now then Just claims else Nothing

-- Separate immutable-original export namespace. Count/last-sequence are
-- signed independently of the account high-water (archive sequences may
-- have gaps). A partial original binds its immutable descriptor leaf and
-- exact byte offset. Neither continuation nor completion conveys rights.
data OriginalExitPartial = OriginalExitPartial
  { exitPartialSequence :: Int64,
    exitPartialOffset :: Int64,
    exitPartialLeaf :: B.ByteString
  }
  deriving (Eq)

mkOriginalExitPartial :: Int64 -> Int64 -> B.ByteString -> Maybe OriginalExitPartial
mkOriginalExitPartial sequenceNo offset leaf
  | sequenceNo > 0 && offset > 0 && offset < 6000000 && B.length leaf == 32 = Just (OriginalExitPartial sequenceNo offset leaf)
  | otherwise = Nothing

data OriginalExitClaims = OriginalExitClaims
  { exitOwner :: AccountId,
    exitEpoch :: UUID,
    exitHighWater :: Int64,
    exitMaximumSequence :: Int64,
    exitTotalCount :: Int64,
    exitCompletedCount :: Int64,
    exitAfterSequence :: Int64,
    exitPartial :: Maybe OriginalExitPartial,
    exitChain :: B.ByteString,
    exitExpires :: Int64
  }
  deriving (Eq)

mkOriginalExitClaims :: AccountId -> UUID -> Int64 -> Int64 -> Int64 -> Int64 -> Int64 -> Maybe OriginalExitPartial -> B.ByteString -> Int64 -> Maybe OriginalExitClaims
mkOriginalExitClaims owner epoch highWater maximumSequence total completed after partial chain expires
  | highWater < 0 || maximumSequence < 0 || maximumSequence > highWater = Nothing
  | total < 0 || total > maximumSequence || completed < 0 || completed > total = Nothing
  | (total == 0) /= (maximumSequence == 0) = Nothing
  | after < completed || after > maximumSequence || (completed == 0) /= (after == 0) = Nothing
  | total - completed > maximumSequence - after = Nothing
  | B.length chain /= 32 || expires <= 0 = Nothing
  | completed == total && (after /= maximumSequence || partial /= Nothing) = Nothing
  | completed < total && after >= maximumSequence = Nothing
  | maybe False (\item -> exitPartialSequence item <= after || exitPartialSequence item > maximumSequence) partial = Nothing
  | otherwise = Just (OriginalExitClaims owner epoch highWater maximumSequence total completed after partial chain expires)

originalExitComplete :: OriginalExitClaims -> Bool
originalExitComplete claims = exitCompletedCount claims == exitTotalCount claims

encodeOriginalExitPage :: CursorSecret -> OriginalExitClaims -> Either DomainError T.Text
encodeOriginalExitPage key claims
  | originalExitComplete claims = Left UnexpectedStorage
  | otherwise = Right (encodeSigned key "oe2" "minimaltype.export.original.page.v2\0" (originalExitPayload claims))

decodeOriginalExitPage :: CursorSecret -> Int64 -> T.Text -> Either DomainError OriginalExitClaims
decodeOriginalExitPage = decodeOriginalExit False "oe2" "minimaltype.export.original.page.v2\0"

encodeOriginalExitCompletion :: CursorSecret -> OriginalExitClaims -> Either DomainError T.Text
encodeOriginalExitCompletion key claims
  | originalExitComplete claims = Right (encodeSigned key "oc2" "minimaltype.export.original.complete.v2\0" (originalExitPayload claims))
  | otherwise = Left UnexpectedStorage

decodeOriginalExitCompletion :: CursorSecret -> Int64 -> T.Text -> Either DomainError OriginalExitClaims
decodeOriginalExitCompletion = decodeOriginalExit True "oc2" "minimaltype.export.original.complete.v2\0"

originalExitPayload :: OriginalExitClaims -> B.ByteString
originalExitPayload claims = TE.encodeUtf8 (T.intercalate "|" fields)
  where
    partialFields = case exitPartial claims of
      Nothing -> ["-", "-", "-"]
      Just item -> [decimal (exitPartialSequence item), decimal (exitPartialOffset item), base64Text (exitPartialLeaf item)]
    fields = [UUID.toText (accountUUID (exitOwner claims)), UUID.toText (exitEpoch claims), decimal (exitHighWater claims), decimal (exitMaximumSequence claims), decimal (exitTotalCount claims), decimal (exitCompletedCount claims), decimal (exitAfterSequence claims)] <> partialFields <> [base64Text (exitChain claims), decimal (exitExpires claims)]

decodeOriginalExit :: Bool -> T.Text -> B.ByteString -> CursorSecret -> Int64 -> T.Text -> Either DomainError OriginalExitClaims
decodeOriginalExit wantComplete version purpose key now token = maybe (Left CursorExpired) Right $ do
  payload <- decodeSigned key version purpose token
  fields <- either (const Nothing) (Just . T.splitOn "|") (TE.decodeUtf8' payload)
  claims <- case fields of
    [ownerText, epochText, highText, maxText, totalText, completedText, afterText, partialSeq, partialOffset, partialLeaf, chainText, expiryText] -> do
      owner <- mkAccountId ownerText
      epoch <- canonicalUuid epochText
      if UUID.toText (accountUUID owner) == ownerText then Just () else Nothing
      highWater <- parseDecimal highText
      maximumSequence <- parseDecimal maxText
      total <- parseDecimal totalText
      completed <- parseDecimal completedText
      after <- parseDecimal afterText
      partial <- case (partialSeq, partialOffset, partialLeaf) of
        ("-", "-", "-") -> Just Nothing
        _ -> Just <$> (parseDecimal partialSeq >>= \seqNo -> parseDecimal partialOffset >>= \offset -> canonicalBase64 partialLeaf >>= mkOriginalExitPartial seqNo offset)
      chain <- canonicalBase64 chainText
      expires <- parseDecimal expiryText
      mkOriginalExitClaims owner epoch highWater maximumSequence total completed after partial chain expires
    _ -> Nothing
  if exitExpires claims > now && originalExitComplete claims == wantComplete then Just claims else Nothing

canonicalUuid :: T.Text -> Maybe UUID
canonicalUuid text = do
  identifier <- UUID.fromText text
  if UUID.toText identifier == text then Just identifier else Nothing

encodeSigned :: CursorSecret -> T.Text -> B.ByteString -> B.ByteString -> T.Text
encodeSigned key version purpose payload =
  T.intercalate "." [version, base64Text payload, base64Text (signature key purpose payload)]

decodeSigned :: CursorSecret -> T.Text -> B.ByteString -> T.Text -> Maybe B.ByteString
decodeSigned key version purpose token = do
  if T.length token <= 2048 then Just () else Nothing
  (payload, suppliedSignature) <- case T.splitOn "." token of
    [candidate, encodedPayload, encodedSignature]
      | candidate == version ->
          (,) <$> canonicalBase64 encodedPayload <*> canonicalBase64 encodedSignature
    _ -> Nothing
  if B.length suppliedSignature == 32 && BA.constEq suppliedSignature (signature key purpose payload)
    then Just payload
    else Nothing

signature :: CursorSecret -> B.ByteString -> B.ByteString -> B.ByteString
signature (CursorSecret key) purpose payload =
  BA.convert (hmac key (purpose <> payload) :: HMAC SHA256)

base64Text :: B.ByteString -> T.Text
base64Text = TE.decodeUtf8 . (convertToBase Base64URLUnpadded :: B.ByteString -> B.ByteString)

canonicalBase64 :: T.Text -> Maybe B.ByteString
canonicalBase64 text = do
  bytes <- either (const Nothing) Just (convertFromBase Base64URLUnpadded (TE.encodeUtf8 text))
  if base64Text bytes == text then Just bytes else Nothing

decimal :: Int64 -> T.Text
decimal = T.pack . show

parseDecimal :: T.Text -> Maybe Int64
parseDecimal text = do
  value <- readMaybe (T.unpack text)
  if value >= 0 && decimal value == text then Just value else Nothing
