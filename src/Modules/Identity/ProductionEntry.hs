{-# LANGUAGE OverloadedStrings #-}

-- Disabled internal verified-result entry adapter. This is not a WebAuthn
-- verifier: trusted caller must prove RP/origin/challenge/UV/signature first.
-- Every mutation uses a dedicated idle connection owned by the caller/slot,
-- not a nested or shared caller-managed transaction. No public runtime route.
module Modules.Identity.ProductionEntry
  ( OnboardingGrant,
    BrowserBinding,
    OnboardingChallenge,
    AuthenticationChallenge,
    UserHandle,
    EntryCredentialId,
    CredentialMetadata,
    TrustedRegistration,
    TrustedAssertion,
    InitialChallenge,
    ProductionGrant,
    mkOnboardingGrant,
    mkBrowserBinding,
    mkOnboardingChallenge,
    mkAuthenticationChallenge,
    mkUserHandle,
    mkEntryCredentialId,
    mkCredentialMetadata,
    mkTrustedRegistration,
    mkTrustedAssertion,
    onboardingChallengeText,
    authenticationChallengeText,
    userHandleText,
    metadataPublicKeyText,
    metadataAlgorithm,
    metadataSignCount,
    metadataBackupEligible,
    metadataBackupState,
    initialChallenge,
    initialUserHandle,
    grantAccount,
    grantBearerText,
    grantExpiresAt,
    issueInitialChallenge,
    issueAuthenticationChallenge,
    lookupAuthenticationCredential,
    completeTrustedRegistration,
    completeTrustedAuthentication,
  )
where

import Core.Types (AccountId, mkAccountId)
import Crypto.Hash (Digest, SHA256, hash)
import Crypto.Random (getRandomBytes)
import qualified Data.ByteArray as BA
import Data.ByteArray.Encoding (Base (Base64URLUnpadded), convertFromBase, convertToBase)
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import qualified Database.PostgreSQL.Simple.ToField as Field
import Database.PostgreSQL.Simple.ToRow (ToRow (..))
import qualified Database.PostgreSQL.Simple.Transaction as Transaction
import Modules.Identity.Token (SecretToken, fingerprintPresentedToken, generateSecretToken, secretTokenDigest, secretTokenText)

-- No Show or exported constructors. Challenge and binding domains are
-- deliberately distinct; the existing bearer/grant text hash remains exact.
newtype OnboardingGrant = OnboardingGrant B.ByteString

newtype BrowserBinding = BrowserBinding B.ByteString

newtype OnboardingChallenge = OnboardingChallenge B.ByteString

newtype AuthenticationChallenge = AuthenticationChallenge B.ByteString

newtype UserHandle = UserHandle B.ByteString

newtype EntryCredentialId = EntryCredentialId B.ByteString

data CredentialMetadata = CredentialMetadata B.ByteString Int Int64 Bool Bool

data TrustedRegistration = TrustedRegistration UserHandle EntryCredentialId CredentialMetadata

data TrustedAssertion = TrustedAssertion EntryCredentialId UserHandle Int64 Int64 Bool Bool Bool

data InitialChallenge = InitialChallenge OnboardingChallenge UserHandle

data ProductionGrant = ProductionGrant AccountId SecretToken UTCTime

-- Exact canonical unpadded Base64URL with bounded encoded length before
-- decoding. Re-encode to reject noncanonical unused tail bits.
canonicalBytes :: Int -> Int -> T.Text -> Maybe B.ByteString
canonicalBytes minimumBytes maximumBytes value
  | T.length value < encodedLength minimumBytes || T.length value > encodedLength maximumBytes = Nothing
  | otherwise = case convertFromBase Base64URLUnpadded (TE.encodeUtf8 value) of
      Left _ -> Nothing
      Right decoded
        | B.length decoded >= minimumBytes
            && B.length decoded <= maximumBytes
            && encodeBytes decoded == value ->
            Just decoded
        | otherwise -> Nothing
  where
    encodedLength count = div (count * 8 + 5) 6

encodeBytes :: B.ByteString -> T.Text
encodeBytes = TE.decodeUtf8 . convertToBase Base64URLUnpadded

domainDigest :: B.ByteString -> B.ByteString -> B.ByteString
domainDigest domain raw = BA.convert (hash (domain <> "\0" <> raw) :: Digest SHA256)

onboardingDigest :: OnboardingChallenge -> B.ByteString
onboardingDigest (OnboardingChallenge raw) = domainDigest "minimaltype.prod.onboarding-challenge.v1" raw

authenticationDigest :: AuthenticationChallenge -> B.ByteString
authenticationDigest (AuthenticationChallenge raw) = domainDigest "minimaltype.prod.authentication-challenge.v1" raw

mkOnboardingGrant :: T.Text -> Maybe OnboardingGrant
mkOnboardingGrant = fmap OnboardingGrant . fingerprintPresentedToken

mkBrowserBinding :: T.Text -> Maybe BrowserBinding
mkBrowserBinding value = BrowserBinding . domainDigest "minimaltype.prod.browser-binding.v1" <$> canonicalBytes 32 32 value

mkOnboardingChallenge :: T.Text -> Maybe OnboardingChallenge
mkOnboardingChallenge = fmap OnboardingChallenge . canonicalBytes 32 32

mkAuthenticationChallenge :: T.Text -> Maybe AuthenticationChallenge
mkAuthenticationChallenge = fmap AuthenticationChallenge . canonicalBytes 32 32

mkUserHandle :: T.Text -> Maybe UserHandle
mkUserHandle = fmap UserHandle . canonicalBytes 32 32

mkEntryCredentialId :: T.Text -> Maybe EntryCredentialId
mkEntryCredentialId = fmap EntryCredentialId . canonicalBytes 1 1023

validCounter :: Int64 -> Bool
validCounter value = value >= 0 && value <= 4294967295

validMetadata :: B.ByteString -> Int -> Int64 -> Bool -> Bool -> Maybe CredentialMetadata
validMetadata publicKey algorithm counter eligible backupState
  | B.length publicKey >= 1
      && B.length publicKey <= 4096
      && elem algorithm [-7, -257]
      && validCounter counter
      && (not backupState || eligible) =
      Just (CredentialMetadata publicKey algorithm counter eligible backupState)
  | otherwise = Nothing

-- Structural shape only. The actual COSE key/algorithm and signature must
-- be independently cryptographically verified by the trusted verifier.
mkCredentialMetadata :: T.Text -> Int -> Int64 -> Bool -> Bool -> Maybe CredentialMetadata
mkCredentialMetadata publicKey algorithm counter eligible backupState = do
  bytes <- canonicalBytes 1 4096 publicKey
  validMetadata bytes algorithm counter eligible backupState

mkTrustedRegistration :: Bool -> UserHandle -> EntryCredentialId -> CredentialMetadata -> Maybe TrustedRegistration
mkTrustedRegistration verifiedUV userHandle credential metadata
  | verifiedUV = Just (TrustedRegistration userHandle credential metadata)
  | otherwise = Nothing

-- The prior values are from the verifier's original metadata lookup, never
-- silently reloaded by this adapter before final CAS. BE is immutable;
-- both old/new BS must be possible for the same eligibility flag.
mkTrustedAssertion :: Bool -> EntryCredentialId -> UserHandle -> Int64 -> Int64 -> Bool -> Bool -> Bool -> Bool -> Maybe TrustedAssertion
mkTrustedAssertion verifiedUV credential userHandle previousCounter nextCounter previousEligible previousState nextEligible nextState
  | verifiedUV
      && validCounter previousCounter
      && validCounter nextCounter
      && previousEligible == nextEligible
      && (not previousState || previousEligible)
      && (not nextState || nextEligible) =
      Just (TrustedAssertion credential userHandle previousCounter nextCounter nextEligible previousState nextState)
  | otherwise = Nothing

onboardingChallengeText :: OnboardingChallenge -> T.Text
onboardingChallengeText (OnboardingChallenge raw) = encodeBytes raw

authenticationChallengeText :: AuthenticationChallenge -> T.Text
authenticationChallengeText (AuthenticationChallenge raw) = encodeBytes raw

userHandleText :: UserHandle -> T.Text
userHandleText (UserHandle raw) = encodeBytes raw

metadataPublicKeyText :: CredentialMetadata -> T.Text
metadataPublicKeyText (CredentialMetadata key _ _ _ _) = encodeBytes key

metadataAlgorithm :: CredentialMetadata -> Int
metadataAlgorithm (CredentialMetadata _ algorithm _ _ _) = algorithm

metadataSignCount :: CredentialMetadata -> Int64
metadataSignCount (CredentialMetadata _ _ counter _ _) = counter

metadataBackupEligible :: CredentialMetadata -> Bool
metadataBackupEligible (CredentialMetadata _ _ _ eligible _) = eligible

metadataBackupState :: CredentialMetadata -> Bool
metadataBackupState (CredentialMetadata _ _ _ _ state) = state

initialChallenge :: InitialChallenge -> OnboardingChallenge
initialChallenge (InitialChallenge challenge _) = challenge

initialUserHandle :: InitialChallenge -> UserHandle
initialUserHandle (InitialChallenge _ handle) = handle

grantAccount :: ProductionGrant -> AccountId
grantAccount (ProductionGrant owner _ _) = owner

grantBearerText :: ProductionGrant -> T.Text
grantBearerText (ProductionGrant _ token _) = secretTokenText token

grantExpiresAt :: ProductionGrant -> UTCTime
grantExpiresAt (ProductionGrant _ _ expiry) = expiry

policyVersion :: Int
policyVersion = 1

inEntryTransaction :: Connection -> IO a -> IO a
inEntryTransaction = Transaction.withTransactionMode (Transaction.TransactionMode Transaction.ReadCommitted Transaction.ReadWrite)

inconsistentStorage :: IO a
inconsistentStorage = ioError (userError "inconsistent production entry storage")

checkedOwner :: UUID -> IO AccountId
checkedOwner identifier = maybe inconsistentStorage pure (mkAccountId (UUID.toText identifier))

issueInitialChallenge :: Connection -> OnboardingGrant -> BrowserBinding -> IO (Maybe InitialChallenge)
issueInitialChallenge connection (OnboardingGrant presented) (BrowserBinding binding) = do
  challenge <- OnboardingChallenge <$> getRandomBytes 32
  inEntryTransaction connection $ do
    rows <-
      query
        connection
        "SELECT account_id,user_handle FROM genesis.prod_issue_initial_onboarding_challenge(?,?,?,?)"
        (Binary presented, Binary (onboardingDigest challenge), Binary binding, policyVersion) ::
        IO [(UUID, Binary B.ByteString)]
    case rows of
      [] -> pure Nothing
      [(owner, Binary handle)] -> do
        -- Only opaque handle and challenge are returned. The grant chooses
        -- its owner inside SQL; no client-supplied owner or leaked options ID.
        _ <- checkedOwner owner
        if B.length handle == 32
          then pure (Just (InitialChallenge challenge (UserHandle handle)))
          else inconsistentStorage
      _ -> inconsistentStorage

issueAuthenticationChallenge :: Connection -> BrowserBinding -> IO (Maybe AuthenticationChallenge)
issueAuthenticationChallenge connection (BrowserBinding binding) = do
  challenge <- AuthenticationChallenge <$> getRandomBytes 32
  inEntryTransaction connection $ do
    rows <-
      query
        connection
        "SELECT genesis.prod_issue_authentication_challenge(?,?,?)"
        (Binary (authenticationDigest challenge), Binary binding, policyVersion) ::
        IO [Only Bool]
    case rows of
      [Only True] -> pure (Just challenge)
      [Only False] -> pure Nothing
      _ -> inconsistentStorage

lookupAuthenticationCredential :: Connection -> AuthenticationChallenge -> BrowserBinding -> EntryCredentialId -> UserHandle -> IO (Maybe CredentialMetadata)
lookupAuthenticationCredential connection challenge (BrowserBinding binding) (EntryCredentialId credential) (UserHandle handle) = do
  rows <-
    query
      connection
      "SELECT public_key_cose,algorithm,sign_count,backup_eligible,backup_state FROM genesis.prod_authentication_credential(?,?,?,?,?)"
      (Binary (authenticationDigest challenge), Binary binding, policyVersion, Binary credential, Binary handle) ::
      IO [(Binary B.ByteString, Int, Int64, Bool, Bool)]
  case rows of
    [] -> pure Nothing
    [(Binary key, algorithm, counter, eligible, backupState)] ->
      maybe inconsistentStorage (pure . Just) (validMetadata key algorithm counter eligible backupState)
    _ -> inconsistentStorage

-- Parameterized query only; no interpolation of client values.
newtype EntryParameters = EntryParameters [Field.Action]

instance ToRow EntryParameters where
  toRow (EntryParameters parameters) = parameters

-- A fresh server token is never caller-selected. No grant escapes until the
-- explicit transaction commits; errors/collisions propagate and roll back.
withFreshGrant :: Connection -> (SecretToken -> IO [(UUID, UTCTime)]) -> IO (Maybe ProductionGrant)
withFreshGrant connection transition = do
  token <- generateSecretToken
  inEntryTransaction connection $ do
    rows <- transition token
    case rows of
      [] -> pure Nothing
      [(owner, expiry)] -> do
        account <- checkedOwner owner
        pure (Just (ProductionGrant account token expiry))
      _ -> inconsistentStorage

completeTrustedRegistration :: Connection -> OnboardingGrant -> OnboardingChallenge -> BrowserBinding -> TrustedRegistration -> IO (Maybe ProductionGrant)
completeTrustedRegistration connection (OnboardingGrant grant) challenge (BrowserBinding binding) (TrustedRegistration (UserHandle handle) (EntryCredentialId credential) (CredentialMetadata key algorithm counter eligible backupState)) =
  withFreshGrant connection $ \token ->
    query
      connection
      "SELECT account_id,session_expires_at FROM genesis.prod_complete_verified_initial_onboarding(?,?,?,?,?,?,?,?,?,?,?,?)"
      ( EntryParameters
          [ Field.toField (Binary grant),
            Field.toField (Binary (onboardingDigest challenge)),
            Field.toField (Binary binding),
            Field.toField policyVersion,
            Field.toField (Binary handle),
            Field.toField (Binary credential),
            Field.toField (Binary key),
            Field.toField algorithm,
            Field.toField counter,
            Field.toField eligible,
            Field.toField backupState,
            Field.toField (Binary (secretTokenDigest token))
          ]
      )

completeTrustedAuthentication :: Connection -> AuthenticationChallenge -> BrowserBinding -> TrustedAssertion -> IO (Maybe ProductionGrant)
completeTrustedAuthentication connection challenge (BrowserBinding binding) (TrustedAssertion (EntryCredentialId credential) (UserHandle handle) previousCounter nextCounter eligible previousState nextState) =
  withFreshGrant connection $ \token ->
    query
      connection
      "SELECT account_id,session_expires_at FROM genesis.prod_complete_verified_authentication(?,?,?,?,?,?,?,?,?,?,?)"
      ( EntryParameters
          [ Field.toField (Binary (authenticationDigest challenge)),
            Field.toField (Binary binding),
            Field.toField policyVersion,
            Field.toField (Binary credential),
            Field.toField (Binary handle),
            Field.toField previousCounter,
            Field.toField nextCounter,
            Field.toField eligible,
            Field.toField previousState,
            Field.toField nextState,
            Field.toField (Binary (secretTokenDigest token))
          ]
      )
