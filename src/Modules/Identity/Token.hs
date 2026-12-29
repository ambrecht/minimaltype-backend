{-# LANGUAGE OverloadedStrings #-}

module Modules.Identity.Token
  ( SecretToken,
    generateSecretToken,
    secretTokenText,
    secretTokenDigest,
    fingerprintPresentedToken,
    RateLimitSecret,
    mkRateLimitSecret,
    rateLimitDigest,
  )
where

import Crypto.Hash (Digest, SHA256, hash)
import Crypto.MAC.HMAC (HMAC, hmac)
import Crypto.Random (getRandomBytes)
import qualified Data.ByteArray as BA
import Data.ByteArray.Encoding (Base (Base64URLUnpadded), convertToBase)
import qualified Data.ByteString as B
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE

-- No Show instance: these values may be delivered only through the dedicated
-- mail or authenticated response boundary, never included in diagnostic output.
newtype SecretToken = SecretToken T.Text

generateSecretToken :: IO SecretToken
generateSecretToken = do
  entropy <- getRandomBytes 48 :: IO B.ByteString
  let encoded = convertToBase Base64URLUnpadded entropy :: B.ByteString
  pure (SecretToken (TE.decodeUtf8 encoded))

secretTokenText :: SecretToken -> T.Text
secretTokenText (SecretToken token) = token

secretTokenDigest :: SecretToken -> B.ByteString
secretTokenDigest = hashTokenText . secretTokenText

fingerprintPresentedToken :: T.Text -> Maybe B.ByteString
fingerprintPresentedToken token
  | T.length token /= 64 = Nothing
  | not (T.all isBase64UrlCharacter token) = Nothing
  | otherwise = Just (hashTokenText token)
  where
    isBase64UrlCharacter character =
      (character >= 'a' && character <= 'z')
        || (character >= 'A' && character <= 'Z')
        || (character >= '0' && character <= '9')
        || character == '-'
        || character == '_'

hashTokenText :: T.Text -> B.ByteString
hashTokenText token = BA.convert (hash (TE.encodeUtf8 token) :: Digest SHA256)

-- The rate-limit key is injected by the trusted caller; no key is embedded in
-- source code or stored in PostgreSQL. Separate prefixes bind each dimension.
newtype RateLimitSecret = RateLimitSecret B.ByteString

mkRateLimitSecret :: B.ByteString -> Maybe RateLimitSecret
mkRateLimitSecret secret
  | B.length secret >= 32 = Just (RateLimitSecret secret)
  | otherwise = Nothing

rateLimitDigest :: RateLimitSecret -> T.Text -> T.Text -> B.ByteString
rateLimitDigest (RateLimitSecret secret) dimension value =
  BA.convert (hmac secret (TE.encodeUtf8 (dimension <> ":" <> value)) :: HMAC SHA256)
