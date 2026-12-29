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
