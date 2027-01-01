{-# LANGUAGE OverloadedStrings #-}

-- Disabled active-only server credential for the archive lane. A distinct
-- key type and header authority, never an identity-issuance credential.
-- No hot rotation, production key configuration or public route activation.
module Infrastructure.HTTP.ProductionArchiveKey
  ( ArchiveServiceKey,
    mkArchiveServiceKey,
    authorizedArchive,
  )
where

import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.CaseInsensitive as CI
import Infrastructure.HTTP.Transport (headerValues, isPrivateLoopbackRequest)
import Network.Wai (Request, requestHeaders)

data ArchiveServiceKey = ArchiveServiceKey B.ByteString B.ByteString

mkArchiveServiceKey :: B.ByteString -> B.ByteString -> Maybe ArchiveServiceKey
mkArchiveServiceKey keyId secret
  | B.length keyId >= 1 && B.length keyId <= 32 && BC.all validId keyId && B.length secret == 64 && BC.all validHex secret =
      Just (ArchiveServiceKey keyId secret)
  | otherwise = Nothing
  where
    validId char = (char >= 'a' && char <= 'z') || (char >= '0' && char <= '9') || char == '-'
    validHex char = (char >= 'a' && char <= 'f') || (char >= '0' && char <= '9')

authorizedArchive :: ArchiveServiceKey -> Request -> Bool
authorizedArchive (ArchiveServiceKey expectedId expectedKey) request =
  isPrivateLoopbackRequest "minimaltype-prod-archive.invalid" request
    && not (any (blockedHeader . CI.foldedCase . fst) (requestHeaders request))
    && case (headerValues "X-MinimalType-Production-Archive-Key-Id" request, headerValues "X-MinimalType-Production-Archive-Key" request) of
      ([presentedId], [presentedKey]) -> presentedId == expectedId && B.length presentedKey == B.length expectedKey && BA.constEq expectedKey presentedKey
      _ -> False
  where
    blockedHeader name =
      any (\prefix -> B.isPrefixOf prefix name) ["sec-fetch-", "x-forwarded-"]
        || (B.isPrefixOf "x-minimaltype-" name && not (elem name ["x-minimaltype-production-archive-key-id", "x-minimaltype-production-archive-key"]))
        || elem name ["proxy-authorization", "referer", "forwarded", "x-real-ip", "x-original-url", "x-rewrite-url"]
