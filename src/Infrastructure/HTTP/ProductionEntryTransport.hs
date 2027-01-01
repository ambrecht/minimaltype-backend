{-# LANGUAGE OverloadedStrings #-}

-- Isolated internal production-entry WAI composition, deliberately not wired
-- into any executable/public/Alpha route. Trusted verifier results only.
module Infrastructure.HTTP.ProductionEntryTransport (productionEntryApplication, productionEntryApplicationWithPools) where

import Core.Error (DomainError (InvalidJson))
import Core.Types (accountUUID)
import qualified Data.Aeson as JSON
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Object, Parser, parseEither)
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Set as S
import qualified Data.Text as T
import Data.Time (defaultTimeLocale, formatTime, getCurrentTime)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple (Connection)
import Infrastructure.DB.ConnectionSlot (DatabaseSlot)
import Infrastructure.DB.ConnectionUse
import Infrastructure.DB.RoleComposition (RoleLane (EntryLane), RolePools)
import Infrastructure.DB.RolePool (PoolResult (..))
import Infrastructure.HTTP.Json (decodeStructuredJson)
import Infrastructure.HTTP.ProductionEntryKey
import Infrastructure.HTTP.Transport
import Modules.Identity.ProductionEntry
import Network.HTTP.Types
import Network.Wai

data EntryRoute = OnboardIssue | OnboardComplete | AuthIssue | AuthCredential | AuthComplete

data EntryCommand
  = IssueOnboard OnboardingGrant BrowserBinding
  | CompleteOnboard OnboardingGrant OnboardingChallenge BrowserBinding TrustedRegistration
  | IssueAuth BrowserBinding
  | LookupAuth AuthenticationChallenge BrowserBinding EntryCredentialId UserHandle
  | CompleteAuth AuthenticationChallenge BrowserBinding TrustedAssertion

-- Exact raw route, no encoded/dot/trailing-slash aliases.
entryRoute :: B.ByteString -> Maybe EntryRoute
entryRoute path = case path of
  "/internal/v1/prod-entry/onboard/challenge" -> Just OnboardIssue
  "/internal/v1/prod-entry/onboard/complete" -> Just OnboardComplete
  "/internal/v1/prod-entry/auth/challenge" -> Just AuthIssue
  "/internal/v1/prod-entry/auth/credential" -> Just AuthCredential
  "/internal/v1/prod-entry/auth/complete" -> Just AuthComplete
  _ -> Nothing

productionEntryApplication :: EntryKeyRing -> DatabaseSlot -> IO Application
productionEntryApplication ring slot = productionEntryApplicationWithAccess ring (slotConnectionUse slot)

productionEntryApplicationWithPools :: EntryKeyRing -> RolePools -> IO Application
productionEntryApplicationWithPools ring pools = productionEntryApplicationWithAccess ring (laneConnectionUse pools EntryLane)

productionEntryApplicationWithAccess :: EntryKeyRing -> ConnectionUse -> IO Application
productionEntryApplicationWithAccess ring access = do
  admission <- newAdmission 2
  let admitted = withResponseAdmission admission (entryApplication ring access)
      dispatch request respond = do
        observed <- getCurrentTime
        if authorizedEntryAt observed ring request
          then admitted request respond
          else withRequestId (pure . forbidden) >>= respond . closeRejectedBody request
  pure dispatch

forbidden :: T.Text -> Response
forbidden requestId = failureResponse requestId status403 "forbidden" False

entryApplication :: EntryKeyRing -> ConnectionUse -> Application
entryApplication ring access request respond =
  withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | not (B.null (rawQueryString request)) = pure (invalidRequest requestId)
      | otherwise = case entryRoute (rawPathInfo request) of
          Nothing -> pure (failureResponse requestId status404 "not_found" False)
          Just selected
            | requestMethod request /= methodPost -> pure (methodNotAllowed "POST" requestId)
            | headerValues hContentType request /= ["application/json"] || not (unambiguousFraming request) -> pure (invalidRequest requestId)
            | otherwise -> readCommand requestId selected
    readCommand requestId selected = do
      body <- readBoundedBody (16 * 1024) request
      case body of
        Left failure -> pure (bodyFailureResponse requestId failure)
        Right bytes ->
          case decodeStructuredJson bytes >>= either (const (Left InvalidJson)) Right . parseEither (parseEntryCommand selected) of
            Left _ -> pure (invalidRequest requestId)
            Right command -> do
              afterBody <- getCurrentTime
              if not (authorizedEntryAt afterBody ring request)
                then pure (forbidden requestId)
                else do
                  result <- tryConnectionUse access $ \connection -> do
                    -- Recheck absolute key expiry immediately before dispatch.
                    observed <- getCurrentTime
                    if authorizedEntryAt observed ring request
                      then executeEntryCommand requestId command connection
                      else pure (forbidden requestId)
                  pure $ case result of
                    PoolUsed response -> response
                    _ -> temporaryFailure requestId

-- Warp owns wire framing. Reject any ambiguous/duplicate framing headers
-- still visible at the WAI layer, never reinterpret ambiguous lengths.
unambiguousFraming :: Request -> Bool
unambiguousFraming request = case (headerValues hContentLength request, headerValues "Transfer-Encoding" request) of
  ([_], []) -> True
  ([], ["chunked"]) -> True
  ([], []) -> True
  _ -> False

expectKeys :: [JSON.Key] -> Object -> Parser ()
expectKeys expected fields
  | S.fromList (KM.keys fields) == S.fromList expected = pure ()
  | otherwise = fail "unexpected fields"

validated :: (T.Text -> Maybe a) -> Object -> JSON.Key -> Parser a
validated constructor fields name =
  fields JSON..: name >>= maybe (fail "invalid canonical field") pure . constructor

parseEntryCommand :: EntryRoute -> JSON.Value -> Parser EntryCommand
parseEntryCommand selected = JSON.withObject "ProductionEntryCommand" $ \fields -> case selected of
  OnboardIssue -> do
    expectKeys ["grant", "binding"] fields
    IssueOnboard <$> validated mkOnboardingGrant fields "grant" <*> validated mkBrowserBinding fields "binding"
  OnboardComplete -> do
    expectKeys ["grant", "challenge", "binding", "credential"] fields
    CompleteOnboard
      <$> validated mkOnboardingGrant fields "grant"
      <*> validated mkOnboardingChallenge fields "challenge"
      <*> validated mkBrowserBinding fields "binding"
      <*> (fields JSON..: "credential" >>= parseTrustedRegistration)
  AuthIssue -> do
    expectKeys ["binding"] fields
    IssueAuth <$> validated mkBrowserBinding fields "binding"
  AuthCredential -> do
    expectKeys ["challenge", "binding", "credentialId", "userHandle"] fields
    LookupAuth
      <$> validated mkAuthenticationChallenge fields "challenge"
      <*> validated mkBrowserBinding fields "binding"
      <*> validated mkEntryCredentialId fields "credentialId"
      <*> validated mkUserHandle fields "userHandle"
  AuthComplete -> do
    expectKeys ["challenge", "binding", "assertion"] fields
    CompleteAuth
      <$> validated mkAuthenticationChallenge fields "challenge"
      <*> validated mkBrowserBinding fields "binding"
      <*> (fields JSON..: "assertion" >>= parseTrustedAssertion)

parseTrustedRegistration :: JSON.Value -> Parser TrustedRegistration
parseTrustedRegistration = JSON.withObject "TrustedRegistration" $ \fields -> do
  expectKeys ["userHandle", "id", "publicKey", "algorithm", "signCount", "backupEligible", "backupState", "verifiedUV"] fields
  handle <- validated mkUserHandle fields "userHandle"
  credential <- validated mkEntryCredentialId fields "id"
  publicKey <- fields JSON..: "publicKey"
  algorithm <- fields JSON..: "algorithm"
  counter <- fields JSON..: "signCount"
  eligible <- fields JSON..: "backupEligible"
  backupState <- fields JSON..: "backupState"
  verifiedUV <- fields JSON..: "verifiedUV"
  metadata <- maybe (fail "credential shape") pure (mkCredentialMetadata publicKey algorithm counter eligible backupState)
  maybe (fail "trusted UV required") pure (mkTrustedRegistration verifiedUV handle credential metadata)

data AssertionState = AssertionState Int64 Bool Bool

parseAssertionState :: JSON.Value -> Parser AssertionState
parseAssertionState = JSON.withObject "AssertionState" $ \fields -> do
  expectKeys ["counter", "backupEligible", "backupState"] fields
  AssertionState <$> fields JSON..: "counter" <*> fields JSON..: "backupEligible" <*> fields JSON..: "backupState"

parseTrustedAssertion :: JSON.Value -> Parser TrustedAssertion
parseTrustedAssertion = JSON.withObject "TrustedAssertion" $ \fields -> do
  expectKeys ["credentialId", "userHandle", "previous", "next", "verifiedUV"] fields
  credential <- validated mkEntryCredentialId fields "credentialId"
  handle <- validated mkUserHandle fields "userHandle"
  AssertionState previousCounter previousEligible previousState <- fields JSON..: "previous" >>= parseAssertionState
  AssertionState nextCounter nextEligible nextState <- fields JSON..: "next" >>= parseAssertionState
  verifiedUV <- fields JSON..: "verifiedUV"
  maybe (fail "assertion shape/UV") pure (mkTrustedAssertion verifiedUV credential handle previousCounter nextCounter previousEligible previousState nextEligible nextState)

executeEntryCommand :: T.Text -> EntryCommand -> Connection -> IO Response
executeEntryCommand requestId command connection = case command of
  IssueOnboard grant binding ->
    maybe (unauthenticated requestId) initialResponse <$> issueInitialChallenge connection grant binding
  CompleteOnboard grant challenge binding registration ->
    maybe (unauthenticated requestId) grantResponse <$> completeTrustedRegistration connection grant challenge binding registration
  IssueAuth binding ->
    maybe (unauthenticated requestId) authenticationResponse <$> issueAuthenticationChallenge connection binding
  LookupAuth challenge binding credential handle ->
    maybe (unauthenticated requestId) metadataResponse <$> lookupAuthenticationCredential connection challenge binding credential handle
  CompleteAuth challenge binding trustedResult ->
    maybe (unauthenticated requestId) grantResponse <$> completeTrustedAuthentication connection challenge binding trustedResult

initialResponse :: InitialChallenge -> Response
initialResponse issued =
  jsonResponse status201 $
    JSON.object ["challenge" JSON..= onboardingChallengeText (initialChallenge issued), "userHandle" JSON..= userHandleText (initialUserHandle issued)]

authenticationResponse :: AuthenticationChallenge -> Response
authenticationResponse challenge = jsonResponse status201 (JSON.object ["challenge" JSON..= authenticationChallengeText challenge])

metadataResponse :: CredentialMetadata -> Response
metadataResponse metadata =
  jsonResponse status200 $
    JSON.object
      [ "publicKey" JSON..= metadataPublicKeyText metadata,
        "algorithm" JSON..= metadataAlgorithm metadata,
        "signCount" JSON..= metadataSignCount metadata,
        "backupEligible" JSON..= metadataBackupEligible metadata,
        "backupState" JSON..= metadataBackupState metadata
      ]

-- Only committed server-to-server grant. Never Set-Cookie or browser/CORS.
grantResponse :: ProductionGrant -> Response
grantResponse grant =
  jsonResponse status201 $
    JSON.object
      [ "accountId" JSON..= UUID.toText (accountUUID (grantAccount grant)),
        "accessToken" JSON..= grantBearerText grant,
        "expiresAt" JSON..= formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" (grantExpiresAt grant)
      ]
