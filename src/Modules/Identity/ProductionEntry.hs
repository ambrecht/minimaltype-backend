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
    LifecycleToken,
    LifecycleAction (..),
    StepupChallenge,
    AddChallenge,
    StepupProof,
    StepupGrant,
    mkLifecycleToken,
    mkStepupChallenge,
    mkAddChallenge,
    mkStepupProof,
    stepupChallengeText,
    addChallengeText,
    stepupGrantAccount,
    stepupGrantProofText,
    stepupGrantExpiresAt,
    issueStepupChallenge,
    lookupStepupCredential,
    completeTrustedStepup,
    issueAddChallenge,
    completeTrustedAdd,
    removeCredential,
    revokeAllSessions,
    listActiveCredentials,
    SessionReference,
    mkSessionReference,
    revokeOtherSession,
    listActiveSessions,
    closureStatus,
    submitClosureRequest,
    cancelClosureRequest,
    EntryRateKey,
    mkEntryRateKey,
    chargeEntryRate,
    chargePreverifyRate,
    registrationCredential,
    assertionCredential,
  )
where

import Core.Types (AccountId, mkAccountId)
import Crypto.Hash (Digest, SHA256, hash)
import Crypto.MAC.HMAC (HMAC, hmac)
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

-- Only the current production bearer digest reaches SQL. The trusted BFF
-- must verify actual WebAuthn RP/origin/challenge/UV/signature before finalizing.
newtype LifecycleToken = LifecycleToken B.ByteString

data LifecycleAction = AddCredential | RemoveCredential EntryCredentialId | RevokeAll | RevokeSession SessionReference | RequestClosure | CancelClosure

-- Independent random identifier, never an authentication token or digest.
newtype SessionReference = SessionReference B.ByteString

mkSessionReference :: T.Text -> Maybe SessionReference
mkSessionReference = fmap SessionReference . canonicalBytes 16 16

newtype StepupChallenge = StepupChallenge B.ByteString

newtype AddChallenge = AddChallenge B.ByteString

newtype StepupProof = StepupProof B.ByteString

data StepupGrant = StepupGrant AccountId SecretToken UTCTime

mkLifecycleToken :: T.Text -> Maybe LifecycleToken
mkLifecycleToken = fmap LifecycleToken . fingerprintPresentedToken

mkStepupChallenge :: T.Text -> Maybe StepupChallenge
mkStepupChallenge = fmap StepupChallenge . canonicalBytes 32 32

mkAddChallenge :: T.Text -> Maybe AddChallenge
mkAddChallenge = fmap AddChallenge . canonicalBytes 32 32

mkStepupProof :: T.Text -> Maybe StepupProof
mkStepupProof value = StepupProof . domainDigest "minimaltype.prod.stepup-proof.v1" <$> canonicalBytes 48 48 value

stepupChallengeText :: StepupChallenge -> T.Text
stepupChallengeText (StepupChallenge raw) = encodeBytes raw

addChallengeText :: AddChallenge -> T.Text
addChallengeText (AddChallenge raw) = encodeBytes raw

stepupGrantAccount :: StepupGrant -> AccountId
stepupGrantAccount (StepupGrant account _ _) = account

stepupGrantProofText :: StepupGrant -> T.Text
stepupGrantProofText (StepupGrant _ token _) = secretTokenText token

stepupGrantExpiresAt :: StepupGrant -> UTCTime
stepupGrantExpiresAt (StepupGrant _ _ expiry) = expiry

stepupDigest :: StepupChallenge -> B.ByteString
stepupDigest (StepupChallenge raw) = domainDigest "minimaltype.prod.stepup-challenge.v1" raw

addDigest :: AddChallenge -> B.ByteString
addDigest (AddChallenge raw) = domainDigest "minimaltype.prod.add-challenge.v1" raw

actionFields :: LifecycleAction -> (T.Text, Maybe (Binary B.ByteString))
actionFields action = case action of
  AddCredential -> ("add-credential", Nothing)
  RemoveCredential (EntryCredentialId credential) -> ("remove-credential", Just (Binary credential))
  RevokeAll -> ("revoke-all", Nothing)
  RequestClosure -> ("request-closure", Nothing)
  CancelClosure -> ("cancel-closure", Nothing)
  RevokeSession (SessionReference reference) -> ("revoke-session", Just (Binary reference))

boolResult :: [Only Bool] -> IO Bool
boolResult [Only value] = pure value
boolResult _ = inconsistentStorage

issueStepupChallenge :: Connection -> LifecycleToken -> BrowserBinding -> LifecycleAction -> IO (Maybe StepupChallenge)
issueStepupChallenge connection (LifecycleToken token) (BrowserBinding binding) action = do
  challenge <- StepupChallenge <$> getRandomBytes 32
  let (name, target) = actionFields action
  inEntryTransaction connection $ do
    accepted <- query connection "SELECT genesis.prod_issue_stepup_challenge(?,?,?,?,?,?)" (Binary token, Binary (stepupDigest challenge), Binary binding, policyVersion, name, target) >>= boolResult
    pure (if accepted then Just challenge else Nothing)

lookupStepupCredential :: Connection -> LifecycleToken -> StepupChallenge -> BrowserBinding -> LifecycleAction -> EntryCredentialId -> UserHandle -> IO (Maybe CredentialMetadata)
lookupStepupCredential connection (LifecycleToken token) challenge (BrowserBinding binding) action (EntryCredentialId credential) (UserHandle handle) = do
  let (name, target) = actionFields action
  rows <- query connection "SELECT public_key_cose,algorithm,sign_count,backup_eligible,backup_state FROM genesis.prod_stepup_credential(?,?,?,?,?,?,?,?)" (Binary token, Binary (stepupDigest challenge), Binary binding, policyVersion, name, target, Binary credential, Binary handle) :: IO [(Binary B.ByteString, Int, Int64, Bool, Bool)]
  case rows of
    [] -> pure Nothing
    [(Binary key, algorithm, counter, eligible, backupState)] -> maybe inconsistentStorage (pure . Just) (validMetadata key algorithm counter eligible backupState)
    _ -> inconsistentStorage

completeTrustedStepup :: Connection -> LifecycleToken -> StepupChallenge -> BrowserBinding -> LifecycleAction -> TrustedAssertion -> IO (Maybe StepupGrant)
completeTrustedStepup connection (LifecycleToken token) challenge (BrowserBinding binding) action (TrustedAssertion (EntryCredentialId credential) (UserHandle handle) previousCounter nextCounter eligible previousState nextState) = do
  secret <- generateSecretToken
  StepupProof proof <- maybe inconsistentStorage pure (mkStepupProof (secretTokenText secret))
  let (name, target) = actionFields action
  inEntryTransaction connection $ do
    rows <-
      query
        connection
        "SELECT account_id,proof_expires_at FROM genesis.prod_complete_verified_stepup(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
        (EntryParameters [Field.toField (Binary token), Field.toField (Binary (stepupDigest challenge)), Field.toField (Binary binding), Field.toField policyVersion, Field.toField name, Field.toField target, Field.toField (Binary credential), Field.toField (Binary handle), Field.toField previousCounter, Field.toField nextCounter, Field.toField eligible, Field.toField previousState, Field.toField nextState, Field.toField True, Field.toField (Binary proof)]) ::
        IO [(UUID, UTCTime)]
    case rows of
      [] -> pure Nothing
      [(owner, expiry)] -> do
        account <- checkedOwner owner
        pure (Just (StepupGrant account secret expiry))
      _ -> inconsistentStorage

issueAddChallenge :: Connection -> LifecycleToken -> StepupProof -> BrowserBinding -> IO (Maybe (AddChallenge, UserHandle))
issueAddChallenge connection (LifecycleToken token) (StepupProof proof) (BrowserBinding binding) = do
  challenge <- AddChallenge <$> getRandomBytes 32
  inEntryTransaction connection $ do
    rows <- query connection "SELECT account_id,user_handle FROM genesis.prod_issue_add_registration_challenge(?,?,?,?,?)" (Binary token, Binary proof, Binary (addDigest challenge), Binary binding, policyVersion) :: IO [(UUID, Binary B.ByteString)]
    case rows of
      [] -> pure Nothing
      [(owner, Binary handle)] -> do
        _ <- checkedOwner owner
        if B.length handle == 32 then pure (Just (challenge, UserHandle handle)) else inconsistentStorage
      _ -> inconsistentStorage

completeTrustedAdd :: Connection -> LifecycleToken -> StepupProof -> AddChallenge -> BrowserBinding -> TrustedRegistration -> IO Bool
completeTrustedAdd connection (LifecycleToken token) (StepupProof proof) challenge (BrowserBinding binding) (TrustedRegistration (UserHandle handle) (EntryCredentialId credential) (CredentialMetadata key algorithm counter eligible backupState)) =
  inEntryTransaction connection $
    query
      connection
      "SELECT genesis.prod_complete_verified_add_registration(?,?,?,?,?,?,?,?,?,?,?,?,?)"
      (EntryParameters [Field.toField (Binary token), Field.toField (Binary proof), Field.toField (Binary (addDigest challenge)), Field.toField (Binary binding), Field.toField policyVersion, Field.toField (Binary handle), Field.toField (Binary credential), Field.toField (Binary key), Field.toField algorithm, Field.toField counter, Field.toField eligible, Field.toField backupState, Field.toField True])
      >>= boolResult

revocationResult :: [Only Int64] -> IO (Maybe Int64)
revocationResult [] = pure Nothing
revocationResult [Only count] | count >= 0 = pure (Just count)
revocationResult _ = inconsistentStorage

removeCredential :: Connection -> LifecycleToken -> StepupProof -> BrowserBinding -> EntryCredentialId -> IO (Maybe Int64)
removeCredential connection (LifecycleToken token) (StepupProof proof) (BrowserBinding binding) (EntryCredentialId credential) =
  inEntryTransaction connection $ query connection "SELECT revoked_sessions FROM genesis.prod_remove_credential(?,?,?,?)" (Binary token, Binary proof, Binary binding, Binary credential) >>= revocationResult

revokeAllSessions :: Connection -> LifecycleToken -> StepupProof -> BrowserBinding -> IO (Maybe Int64)
revokeAllSessions connection (LifecycleToken token) (StepupProof proof) (BrowserBinding binding) =
  inEntryTransaction connection $ query connection "SELECT revoked_sessions FROM genesis.prod_revoke_all_sessions(?,?,?)" (Binary token, Binary proof, Binary binding) >>= revocationResult

-- Valid current session always has at least its own live credential. Empty
-- means invalid authority; excessive active rows fail closed, never truncate.
listActiveCredentials :: Connection -> LifecycleToken -> IO (Maybe [(T.Text, UTCTime, Bool)])
listActiveCredentials connection (LifecycleToken token) = inEntryTransaction connection $ do
  rows <- query connection "SELECT credential_id,created_at,current_key FROM genesis.prod_list_active_credentials(?)" (Only (Binary token)) :: IO [(Binary B.ByteString, UTCTime, Bool)]
  case rows of
    [] -> pure Nothing
    _
      | length rows <= 100 && length (filter (\(_, _, current) -> current) rows) == 1 && all valid rows ->
          pure (Just [(encodeBytes credential, created, current) | (Binary credential, created, current) <- rows])
      | otherwise -> inconsistentStorage
  where
    valid (Binary credential, _, _) = B.length credential >= 1 && B.length credential <= 1023

revokeOtherSession :: Connection -> LifecycleToken -> StepupProof -> BrowserBinding -> SessionReference -> IO (Maybe Int64)
revokeOtherSession connection (LifecycleToken token) (StepupProof proof) (BrowserBinding binding) (SessionReference reference) =
  inEntryTransaction connection $
    query
      connection
      "SELECT revoked_sessions FROM genesis.prod_revoke_other_session(?,?,?,?)"
      (Binary token, Binary proof, Binary binding, Binary reference)
      >>= revocationResult

listActiveSessions :: Connection -> LifecycleToken -> IO (Maybe [(T.Text, T.Text, UTCTime, UTCTime, Bool)])
listActiveSessions connection (LifecycleToken token) = inEntryTransaction connection $ do
  rows <-
    query
      connection
      "SELECT session_ref,credential_id,created_at,expires_at,current_session FROM genesis.prod_list_active_sessions(?)"
      (Only (Binary token)) ::
      IO [(Binary B.ByteString, Binary B.ByteString, UTCTime, UTCTime, Bool)]
  case rows of
    [] -> pure Nothing
    _
      | length rows <= 100 && length (filter (\(_, _, _, _, current) -> current) rows) == 1 && all valid rows ->
          pure
            ( Just
                [ (encodeBytes reference, encodeBytes credential, created, expiry, current)
                  | (Binary reference, Binary credential, created, expiry, current) <- rows
                ]
            )
      | otherwise -> inconsistentStorage
  where
    valid (Binary reference, Binary credential, created, expiry, _) =
      B.length reference == 16 && B.length credential >= 1 && B.length credential <= 1023 && created < expiry

-- Separate backend-only key; never expose opaque subject hashes or key.
newtype EntryRateKey = EntryRateKey B.ByteString

mkEntryRateKey :: B.ByteString -> Maybe EntryRateKey
mkEntryRateKey raw
  | B.length raw == 64 = Just (EntryRateKey raw)
  | otherwise = Nothing

registrationCredential :: TrustedRegistration -> EntryCredentialId
registrationCredential (TrustedRegistration _ credential _) = credential

assertionCredential :: TrustedAssertion -> EntryCredentialId
assertionCredential (TrustedAssertion credential _ _ _ _ _ _) = credential

chargeEntryRate ::
  Connection ->
  EntryRateKey ->
  Maybe LifecycleToken ->
  Maybe BrowserBinding ->
  Maybe EntryCredentialId ->
  Maybe OnboardingGrant ->
  IO Bool
chargeEntryRate connection (EntryRateKey key) bearer binding credential grant = inEntryTransaction connection $ do
  owner <- case bearer of
    Nothing -> pure Nothing
    Just (LifecycleToken token) -> do
      rows <- query connection "SELECT genesis.prod_rate_authenticated_owner(?)" (Only (Binary token)) :: IO [Only (Maybe UUID)]
      case rows of
        [Only result] -> pure result
        _ -> inconsistentStorage
  let keyed domain raw = Binary (BA.convert (hmac key ("minimaltype.prod.rate.v1\0" <> domain <> "\0" <> raw) :: HMAC SHA256) :: B.ByteString)
      browserKey (BrowserBinding raw) = keyed "binding" raw
      credentialKey (EntryCredentialId raw) = keyed "credential" raw
      grantKey (OnboardingGrant raw) = keyed "grant" raw
      ownerKey = keyed "owner" . TE.encodeUtf8 . UUID.toText
  query
    connection
    "SELECT genesis.prod_charge_entry_rate(?,?,?,?)"
    (browserKey <$> binding, credentialKey <$> credential, ownerKey <$> owner, grantKey <$> grant)
    >>= boolResult

-- Separate cost admission for the trusted verifier, without an identity
-- lookup or a claim that the presented credential exists.
chargePreverifyRate :: Connection -> EntryRateKey -> BrowserBinding -> EntryCredentialId -> IO Bool
chargePreverifyRate connection (EntryRateKey key) (BrowserBinding binding) (EntryCredentialId credential) =
  inEntryTransaction connection $
    query
      connection
      "SELECT genesis.prod_charge_preverify_rate(?,?)"
      (keyed "binding" binding, keyed "credential" credential)
      >>= boolResult
  where
    keyed domain raw =
      Binary (BA.convert (hmac key ("minimaltype.prod.preverify-rate.v1\0" <> domain <> "\0" <> raw) :: HMAC SHA256) :: B.ByteString)

-- Closure request only: no disabling, deletion, or change of authority.
closureStatus :: Connection -> LifecycleToken -> IO (Maybe (T.Text, Maybe UTCTime, Maybe UTCTime))
closureStatus connection (LifecycleToken token) = inEntryTransaction connection $ do
  rows <- query connection "SELECT request_status,requested_at,cancelled_at FROM genesis.prod_closure_status(?)" (Only (Binary token))
  case rows of
    [] -> pure Nothing
    [row@("none", Nothing, Nothing)] -> pure (Just row)
    [row@("pending", Just _, Nothing)] -> pure (Just row)
    [row@("cancelled", Just requested, Just cancelled)] | cancelled >= requested -> pure (Just row)
    _ -> inconsistentStorage

submitClosureRequest :: Connection -> LifecycleToken -> StepupProof -> BrowserBinding -> IO Bool
submitClosureRequest connection (LifecycleToken token) (StepupProof proof) (BrowserBinding binding) =
  inEntryTransaction connection $ query connection "SELECT genesis.prod_submit_closure_request(?,?,?)" (Binary token, Binary proof, Binary binding) >>= boolResult

cancelClosureRequest :: Connection -> LifecycleToken -> StepupProof -> BrowserBinding -> IO Bool
cancelClosureRequest connection (LifecycleToken token) (StepupProof proof) (BrowserBinding binding) =
  inEntryTransaction connection $ query connection "SELECT genesis.prod_cancel_closure_request(?,?,?)" (Binary token, Binary proof, Binary binding) >>= boolResult
