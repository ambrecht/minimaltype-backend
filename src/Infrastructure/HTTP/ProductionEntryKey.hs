{-# LANGUAGE OverloadedStrings #-}

-- Disabled server-only entry-lane credentials. No production config or hot
-- rotation mechanism: a replacement ring removes the prior key explicitly.
module Infrastructure.HTTP.ProductionEntryKey
  ( EntryServiceKey,
    EntryKeyRing,
    mkEntryServiceKey,
    mkEntryKeyRing,
    authorizedEntryAt,
    authorizedLifecycleAt,
  )
where

import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.CaseInsensitive as CI
import Data.Time (UTCTime, diffUTCTime)
import Infrastructure.HTTP.Transport (headerValues, isPrivateLoopbackRequest)
import Network.HTTP.Types (hAuthorization)
import Network.Wai (Request, requestHeaders)

-- Nonsecret key ID and canonical 256-bit lowercase hex server credential.
-- No Show, raw secret accessor or arbitrary key scope.
data EntryServiceKey = EntryServiceKey B.ByteString B.ByteString

data EntryKeyRing = EntryKeyRing EntryServiceKey (Maybe (EntryServiceKey, UTCTime))

mkEntryServiceKey :: B.ByteString -> B.ByteString -> Maybe EntryServiceKey
mkEntryServiceKey keyId secret
  | B.length keyId >= 1
      && B.length keyId <= 32
      && BC.all validId keyId
      && B.length secret == 64
      && BC.all validHex secret =
      Just (EntryServiceKey keyId secret)
  | otherwise = Nothing
  where
    validId char = (char >= 'a' && char <= 'z') || (char >= '0' && char <= '9') || char == '-'
    validHex char = (char >= 'a' && char <= 'f') || (char >= '0' && char <= '9')

-- Construct from trusted configuration observation time, with an absolute
-- nonrolling previous-key expiry. An active-only replacement ring revokes
-- the previous key; already dispatched transactions are not interrupted.
mkEntryKeyRing :: UTCTime -> EntryServiceKey -> Maybe (EntryServiceKey, UTCTime) -> Maybe EntryKeyRing
mkEntryKeyRing _ active Nothing = Just (EntryKeyRing active Nothing)
mkEntryKeyRing now active (Just (previous, expires))
  | distinctKeys active previous
      && diffUTCTime expires now > 0
      && diffUTCTime expires now <= 600 =
      Just (EntryKeyRing active (Just (previous, expires)))
  | otherwise = Nothing
  where
    distinctKeys (EntryServiceKey firstId firstKey) (EntryServiceKey secondId secondKey) =
      firstId /= secondId && not (BA.constEq firstKey secondKey)

authorizedEntryAt :: UTCTime -> EntryKeyRing -> Request -> Bool
authorizedEntryAt observed (EntryKeyRing active previous) request =
  isPrivateLoopbackRequest "minimaltype-prod-entry.invalid" request
    && not (any (blockedHeader . CI.foldedCase . fst) (requestHeaders request))
    && case (headerValues "X-MinimalType-Production-Entry-Key-Id" request, headerValues "X-MinimalType-Production-Entry-Key" request) of
      ([presentedId], [presentedKey]) ->
        matches active presentedId presentedKey
          || maybe False (\(old, expiry) -> observed < expiry && matches old presentedId presentedKey) previous
      _ -> False
  where
    matches (EntryServiceKey expectedId expectedKey) presentedId presentedKey =
      presentedId == expectedId
        && B.length presentedKey == B.length expectedKey
        && BA.constEq expectedKey presentedKey

    blockedHeader name =
      any (\prefix -> B.isPrefixOf prefix name) ["sec-fetch-", "x-forwarded-"]
        || (B.isPrefixOf "x-minimaltype-" name && not (elem name ["x-minimaltype-production-entry-key-id", "x-minimaltype-production-entry-key"]))
        || elem
          name
          [ "authorization",
            "proxy-authorization",
            "referer",
            "forwarded",
            "x-real-ip",
            "x-original-url",
            "x-rewrite-url",
            "x-expected-account",
            "x-minimaltype-alpha-key",
            "x-minimaltype-archive-key",
            "x-minimaltype-bearer-key"
          ]

-- Only the seven explicitly selected lifecycle routes use this boundary.
-- Existing initial entry routes still reject Authorization entirely.
authorizedLifecycleAt :: UTCTime -> EntryKeyRing -> Request -> Bool
authorizedLifecycleAt observed ring request =
  length (headerValues hAuthorization request) <= 1
    && authorizedEntryAt observed ring (request {requestHeaders = filter ((/= hAuthorization) . fst) (requestHeaders request)})
