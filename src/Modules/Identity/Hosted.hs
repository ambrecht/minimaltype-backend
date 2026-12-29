{-# LANGUAGE OverloadedStrings #-}

-- The owner is provisioned offline. Only the authenticated BFF can attest
-- that a WebAuthn ceremony was cryptographically verified; this module
-- persists its one-use challenge, credential state and ordinary bearer grant.
module Modules.Identity.Hosted
  ( Ceremony (..),
    CeremonyChallenge,
    BootstrapToken,
    CredentialId,
    PasskeyCredential,
    mkCeremonyChallenge,
    mkBootstrapToken,
    mkCredentialId,
    mkPasskeyCredential,
    validCounter,
    OwnerCredentials (..),
    credentialIdText,
    credentialKeyText,
    credentialCounter,
    credentialTransports,
    HostedGrant (..),
    loadOwnerCredentials,
    issueCeremonyChallenge,
    registerVerifiedCredential,
    authenticateVerifiedCredential,
  )
where

import Core.Types (AccountId, mkAccountId)
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.ByteArray as BA
import Data.ByteArray.Encoding (Base (Base64URLUnpadded), convertFromBase, convertToBase)
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Set as S
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Database.PostgreSQL.Simple.Types (PGArray (..))
import Modules.Identity.Token (SecretToken, fingerprintPresentedToken, generateSecretToken, secretTokenDigest, secretTokenText)

data Ceremony = Registration | Authentication

newtype CeremonyChallenge = CeremonyChallenge B.ByteString

newtype BootstrapToken = BootstrapToken B.ByteString

newtype CredentialId = CredentialId T.Text

data PasskeyCredential = PasskeyCredential CredentialId T.Text Int64 [T.Text]

data OwnerCredentials = OwnerCredentials AccountId [PasskeyCredential]

-- Intentionally no Show instances on ceremony or credential records.
data HostedGrant = HostedGrant AccountId T.Text UTCTime

mkCeremonyChallenge :: T.Text -> Maybe CeremonyChallenge
mkCeremonyChallenge value
  | T.length value >= 43 && T.length value <= 128 && canonicalBase64url value =
      Just (CeremonyChallenge (BA.convert (hash (TE.encodeUtf8 value) :: Digest SHA256)))
  | otherwise = Nothing

mkBootstrapToken :: T.Text -> Maybe BootstrapToken
mkBootstrapToken = fmap BootstrapToken . fingerprintPresentedToken

mkCredentialId :: T.Text -> Maybe CredentialId
mkCredentialId value
  | T.length value <= 2048 && canonicalBase64url value = Just (CredentialId value)
  | otherwise = Nothing

mkPasskeyCredential :: T.Text -> T.Text -> Int64 -> [T.Text] -> Maybe PasskeyCredential
mkPasskeyCredential identifier key counter transports = do
  credential <- mkCredentialId identifier
  if T.length key <= 4096 && canonicalBase64url key && validCounter counter && validTransports transports
    then Just (PasskeyCredential credential key counter transports)
    else Nothing

canonicalBase64url :: T.Text -> Bool
canonicalBase64url value
  | T.null value = False
  | otherwise = case convertFromBase Base64URLUnpadded (TE.encodeUtf8 value) of
      Left _ -> False
      Right decoded -> (convertToBase Base64URLUnpadded (decoded :: B.ByteString) :: B.ByteString) == TE.encodeUtf8 value

validCounter :: Int64 -> Bool
validCounter counter = counter >= 0 && counter <= 4294967295

validTransports :: [T.Text] -> Bool
validTransports transports =
  length transports <= 8
    && S.size (S.fromList transports) == length transports
    && all (\transport -> transport `elem` ["usb", "nfc", "ble", "internal", "hybrid", "smart-card", "cable"]) transports

credentialIdText :: PasskeyCredential -> T.Text
credentialIdText (PasskeyCredential (CredentialId identifier) _ _ _) = identifier

credentialKeyText :: PasskeyCredential -> T.Text
credentialKeyText (PasskeyCredential _ key _ _) = key

credentialCounter :: PasskeyCredential -> Int64
credentialCounter (PasskeyCredential _ _ counter _) = counter

credentialTransports :: PasskeyCredential -> [T.Text]
credentialTransports (PasskeyCredential _ _ _ transports) = transports

loadOwnerCredentials :: Connection -> IO (Maybe OwnerCredentials)
loadOwnerCredentials connection = do
  rows <-
    query_
      connection
      "SELECT owner_id, credential_id, public_key, counter, transports FROM genesis.alpha_credentials_for_owner()" ::
      IO [(UUID, Maybe T.Text, Maybe T.Text, Maybe Int64, Maybe (PGArray T.Text))]
  case rows of
    [] -> pure Nothing
    [(owner, Nothing, Nothing, Nothing, Nothing)] ->
      Just . flip OwnerCredentials [] <$> checkedOwner owner
    [(owner, Just identifier, Just key, Just counter, Just (PGArray transports))] -> do
      account <- checkedOwner owner
      credential <- maybe inconsistentStorage pure (mkPasskeyCredential identifier key counter transports)
      pure (Just (OwnerCredentials account [credential]))
    _ -> inconsistentStorage

issueCeremonyChallenge :: Connection -> Ceremony -> CeremonyChallenge -> Maybe BootstrapToken -> IO Bool
issueCeremonyChallenge connection ceremony (CeremonyChallenge digest) bootstrap = do
  let purpose :: T.Text
      purpose = case ceremony of
        Registration -> "register"
        Authentication -> "authenticate"
      bootstrapDigest = fmap (\(BootstrapToken value) -> Binary value) bootstrap
  rows <-
    query
      connection
      "SELECT genesis.alpha_issue_challenge(?, ?, ?)"
      (Binary digest, purpose, bootstrapDigest) ::
      IO [Only Bool]
  case rows of
    [Only admitted] -> pure admitted
    _ -> inconsistentStorage

registerVerifiedCredential :: Connection -> CeremonyChallenge -> BootstrapToken -> PasskeyCredential -> IO (Maybe HostedGrant)
registerVerifiedCredential connection (CeremonyChallenge digest) (BootstrapToken bootstrap) credential =
  commitGrant connection $ \accessToken ->
    query
      connection
      "SELECT account_id, session_expires_at FROM genesis.alpha_register_credential(?, ?, ?, ?, ?, ?, ?)"
      ( Binary digest,
        Binary bootstrap,
        credentialIdText credential,
        credentialKeyText credential,
        credentialCounter credential,
        PGArray (credentialTransports credential),
        Binary (secretTokenDigest accessToken)
      )

authenticateVerifiedCredential :: Connection -> CeremonyChallenge -> CredentialId -> Int64 -> Int64 -> IO (Maybe HostedGrant)
authenticateVerifiedCredential connection (CeremonyChallenge digest) (CredentialId identifier) previousCounter newCounter
  | not (validCounter previousCounter && validCounter newCounter) = pure Nothing
  | otherwise =
      commitGrant connection $ \accessToken ->
        query
          connection
          "SELECT account_id, session_expires_at FROM genesis.alpha_authenticate_credential(?, ?, ?, ?, ?)"
          (Binary digest, identifier, previousCounter, newCounter, Binary (secretTokenDigest accessToken))

commitGrant :: Connection -> (SecretToken -> IO [(UUID, UTCTime)]) -> IO (Maybe HostedGrant)
commitGrant connection issue = do
  accessToken <- generateSecretToken
  withTransaction connection $ do
    rows <- issue accessToken
    case rows of
      [] -> pure Nothing
      [(owner, expiry)] -> do
        account <- checkedOwner owner
        pure (Just (HostedGrant account (secretTokenText accessToken) expiry))
      _ -> inconsistentStorage

checkedOwner :: UUID -> IO AccountId
checkedOwner identifier = maybe inconsistentStorage pure (mkAccountId (UUID.toText identifier))

inconsistentStorage :: IO a
inconsistentStorage = ioError (userError "inconsistent hosted identity state")
