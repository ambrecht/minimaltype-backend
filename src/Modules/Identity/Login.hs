{-# LANGUAGE OverloadedStrings #-}

module Modules.Identity.Login
  ( LoginInputError (..),
    IdentityStorageFailure,
    ChallengeDelivery,
    deliveryEmail,
    deliveryToken,
    SessionGrant,
    grantAccount,
    grantAccessToken,
    grantExpiresAt,
    requestMagicLink,
    redeemMagicLink,
  )
where

import Control.Exception (Exception, throwIO)
import Core.Types
import qualified Data.ByteString as B
import Data.Char (isAlphaNum, isAscii)
import qualified Data.Text as T
import Data.Time (UTCTime)
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Modules.Identity.Token

data LoginInputError = InvalidEmailAddress | InvalidTrustedCaller
  deriving (Eq, Show)

data IdentityStorageFailure = UnexpectedIdentityStorage deriving (Show)

instance Exception IdentityStorageFailure

-- Plain addresses and tokens belong exclusively to the synthetic mail/response
-- boundary. These two types deliberately do not derive Show.
data ChallengeDelivery = ChallengeDelivery T.Text SecretToken

deliveryEmail :: ChallengeDelivery -> T.Text
deliveryEmail (ChallengeDelivery email _) = email

deliveryToken :: ChallengeDelivery -> T.Text
deliveryToken (ChallengeDelivery _ token) = secretTokenText token

data SessionGrant = SessionGrant AccountId SecretToken UTCTime

grantAccount :: SessionGrant -> AccountId
grantAccount (SessionGrant account _ _) = account

grantAccessToken :: SessionGrant -> T.Text
grantAccessToken (SessionGrant _ token _) = secretTokenText token

grantExpiresAt :: SessionGrant -> UTCTime
grantExpiresAt (SessionGrant _ _ expiry) = expiry

-- Conservative ASCII dot-atom/domain subset for the isolated laboratory.
-- Preserve local-part case; only the DNS domain is case-insensitive.
canonicalEmailAddress :: T.Text -> Either LoginInputError T.Text
canonicalEmailAddress input =
  case T.splitOn "@" input of
    [localPart, domainPart]
      | T.length input <= 254,
        validLocalPart localPart,
        validDomain domainPart ->
          Right (localPart <> "@" <> T.toLower domainPart)
    _ -> Left InvalidEmailAddress
  where
    validLocalPart localPart =
      T.length localPart <= 64
        && all validDotAtom (T.splitOn "." localPart)
    validDotAtom atom =
      not (T.null atom) && T.all isAtomCharacter atom
    isAtomCharacter character =
      isAscii character
        && (isAlphaNum character || character `elem` ("!#$%&'*+-/=?^_`{|}~" :: String))
    validDomain domainPart =
      let labels = T.splitOn "." domainPart
       in length labels >= 2 && all validDomainLabel labels
    validDomainLabel label =
      not (T.null label)
        && T.length label <= 63
        && not (T.isPrefixOf "-" label || T.isSuffixOf "-" label)
        && T.all (\character -> isAscii character && (isAlphaNum character || character == '-')) label

-- This function is not a public HTTP handler. The caller discriminator must
-- come from trusted connection metadata, not client-supplied headers/body.
-- Only a newly admitted challenge returns a synthetic delivery envelope.
-- Known and unknown email addresses take the same issue path.
requestMagicLink ::
  Connection ->
  RateLimitSecret ->
  T.Text ->
  T.Text ->
  IO (Either LoginInputError (Maybe ChallengeDelivery))
requestMagicLink authConnection rateSecret trustedCaller email =
  case canonicalEmailAddress email of
    Left invalidEmail -> pure (Left invalidEmail)
    Right canonicalEmail
      | T.null trustedCaller || T.length trustedCaller > 256 ->
          pure (Left InvalidTrustedCaller)
      | otherwise -> do
          challengeToken <- generateSecretToken
          let addressKey = rateLimitDigest rateSecret "address" canonicalEmail
              callerKey = rateLimitDigest rateSecret "caller" trustedCaller
          admitted <- recordChallenge authConnection canonicalEmail challengeToken addressKey callerKey
          pure $
            Right $
              if admitted then Just (ChallengeDelivery canonicalEmail challengeToken) else Nothing

recordChallenge ::
  Connection ->
  T.Text ->
  SecretToken ->
  B.ByteString ->
  B.ByteString ->
  IO Bool
recordChallenge authConnection email challengeToken addressKey callerKey =
  withTransaction authConnection $ do
    result <-
      query
        authConnection
        "SELECT genesis.issue_login_challenge(?, ?, ?, ?)"
        (Binary (secretTokenDigest challengeToken), email, Binary addressKey, Binary callerKey) ::
        IO [Only Bool]
    case result of
      [Only admitted] -> pure admitted
      _ -> throwIO UnexpectedIdentityStorage

-- Invalid, expired and already-consumed challenges all return Nothing.
-- A successful response is made only after the actual database transaction
-- commits the verified identity, consumed challenge and hashed session token.
redeemMagicLink :: Connection -> T.Text -> IO (Maybe SessionGrant)
redeemMagicLink authConnection presentedChallenge =
  case fingerprintPresentedToken presentedChallenge of
    Nothing -> pure Nothing
    Just challengeDigest -> do
      accessToken <- generateSecretToken
      committed <- redeemVerifiedChallenge authConnection challengeDigest accessToken
      pure $ fmap (\(account, expiry) -> SessionGrant account accessToken expiry) committed

redeemVerifiedChallenge ::
  Connection ->
  B.ByteString ->
  SecretToken ->
  IO (Maybe (AccountId, UTCTime))
redeemVerifiedChallenge authConnection challengeDigest accessToken =
  withTransaction authConnection $ do
    grants <-
      query
        authConnection
        "SELECT account_id, session_expires_at \
        \FROM genesis.redeem_login_challenge(?, ?)"
        (Binary challengeDigest, Binary (secretTokenDigest accessToken)) ::
        IO [(UUID, UTCTime)]
    case grants of
      [] -> pure Nothing
      [(owner, expiry)] ->
        case mkAccountId (UUID.toText owner) of
          Just account -> pure (Just (account, expiry))
          Nothing -> throwIO UnexpectedIdentityStorage
      _ -> throwIO UnexpectedIdentityStorage
