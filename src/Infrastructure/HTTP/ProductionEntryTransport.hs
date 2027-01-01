{-# LANGUAGE OverloadedStrings #-}

-- Isolated internal production-entry WAI composition, deliberately not wired
-- into any executable/public/Alpha route. Trusted verifier results only.
module Infrastructure.HTTP.ProductionEntryTransport (productionEntryApplication, productionEntryApplicationWithPools, productionEntryApplicationObserved) where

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

data EntryRoute = OnboardIssue | OnboardComplete | AuthIssue | AuthCredential | AuthComplete | Preverify

data EntryCommand
  = IssueOnboard OnboardingGrant BrowserBinding
  | CompleteOnboard OnboardingGrant OnboardingChallenge BrowserBinding TrustedRegistration
  | IssueAuth BrowserBinding
  | LookupAuth AuthenticationChallenge BrowserBinding EntryCredentialId UserHandle
  | CompleteAuth AuthenticationChallenge BrowserBinding TrustedAssertion
  | PreverifyBudget BrowserBinding EntryCredentialId

-- Exact raw route, no encoded/dot/trailing-slash aliases.
entryRoute :: B.ByteString -> Maybe EntryRoute
entryRoute path = case path of
  "/internal/v1/prod-entry/onboard/challenge" -> Just OnboardIssue
  "/internal/v1/prod-entry/onboard/complete" -> Just OnboardComplete
  "/internal/v1/prod-entry/auth/challenge" -> Just AuthIssue
  "/internal/v1/prod-entry/auth/credential" -> Just AuthCredential
  "/internal/v1/prod-entry/auth/complete" -> Just AuthComplete
  "/internal/v1/prod-entry/verify-budget" -> Just Preverify
  _ -> Nothing

productionEntryApplication :: EntryKeyRing -> DatabaseSlot -> IO Application
productionEntryApplication ring slot = fst <$> productionEntryApplicationWithAccess False Nothing ring (slotConnectionUse slot)

productionEntryApplicationWithPools :: EntryRateKey -> EntryKeyRing -> RolePools -> IO Application
productionEntryApplicationWithPools rate ring pools = fst <$> productionEntryApplicationObserved rate ring pools

productionEntryApplicationObserved :: EntryRateKey -> EntryKeyRing -> RolePools -> IO (Application, IO AdmissionStats)
productionEntryApplicationObserved rate ring pools = productionEntryApplicationWithAccess True (Just rate) ring (laneConnectionUse pools EntryLane)

productionEntryApplicationWithAccess :: Bool -> Maybe EntryRateKey -> EntryKeyRing -> ConnectionUse -> IO (Application, IO AdmissionStats)
productionEntryApplicationWithAccess lifecycleEnabled rate ring access = do
  (admission, snapshot) <- newObservedAdmission 2
  let admitted = withResponseAdmission admission (entryApplication rate ring access)
      lifecycle = withResponseAdmission admission (lifecycleApplication rate ring access)
      ownLists = withResponseAdmission admission (ownListApplication rate ring access)
      dispatch request respond = do
        observed <- getCurrentTime
        let isLifecycle = lifecycleEnabled && (isOwnList request || maybe False (const True) (lifecycleRoute (rawPathInfo request)))
            accepted = if isLifecycle then authorizedLifecycleAt else authorizedEntryAt
        if accepted observed ring request
          then (if isLifecycle && isOwnList request then ownLists else if isLifecycle then lifecycle else admitted) request respond
          else withRequestId (pure . forbidden) >>= respond . closeRejectedBody request
  pure (dispatch, snapshot)

forbidden :: T.Text -> Response
forbidden requestId = failureResponse requestId status403 "forbidden" False

entryApplication :: Maybe EntryRateKey -> EntryKeyRing -> ConnectionUse -> Application
entryApplication rate ring access request respond =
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
                      then applyEntryBudget rate requestId command connection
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
  Preverify -> do
    expectKeys ["binding", "credentialId"] fields
    PreverifyBudget <$> validated mkBrowserBinding fields "binding" <*> validated mkEntryCredentialId fields "credentialId"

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
  PreverifyBudget _ _ -> pure (temporaryFailure requestId) -- budget-only route never invokes domain work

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

data LifecycleRoute = StepupIssue | StepupCredential | StepupComplete | AddIssue | AddComplete | Remove | Revoke | RevokeOther | SubmitClosure | CancelClosureRequest

data LifecycleCommand
  = IssueStepup BrowserBinding LifecycleAction
  | LookupStepup BrowserBinding StepupChallenge LifecycleAction EntryCredentialId UserHandle
  | CompleteStepup BrowserBinding StepupChallenge LifecycleAction TrustedAssertion
  | IssueAdd BrowserBinding StepupProof
  | CompleteAdd BrowserBinding StepupProof AddChallenge TrustedRegistration
  | ApplyRemoval BrowserBinding StepupProof EntryCredentialId
  | ApplyRevokeAll BrowserBinding StepupProof
  | ApplyRevokeOther BrowserBinding StepupProof SessionReference
  | ApplyClosure BrowserBinding StepupProof
  | ApplyCancelClosure BrowserBinding StepupProof

lifecycleRoute :: B.ByteString -> Maybe LifecycleRoute
lifecycleRoute path = case path of
  "/internal/v1/prod-entry/stepup/challenge" -> Just StepupIssue
  "/internal/v1/prod-entry/stepup/credential" -> Just StepupCredential
  "/internal/v1/prod-entry/stepup/complete" -> Just StepupComplete
  "/internal/v1/prod-entry/add/challenge" -> Just AddIssue
  "/internal/v1/prod-entry/add/complete" -> Just AddComplete
  "/internal/v1/prod-entry/remove" -> Just Remove
  "/internal/v1/prod-entry/revoke-all" -> Just Revoke
  "/internal/v1/prod-entry/revoke-session" -> Just RevokeOther
  "/internal/v1/prod-entry/closure/request" -> Just SubmitClosure
  "/internal/v1/prod-entry/closure/cancel" -> Just CancelClosureRequest
  _ -> Nothing

parseLifecycleAction :: [JSON.Key] -> Object -> Parser LifecycleAction
parseLifecycleAction common fields = do
  action <- fields JSON..: "action" :: Parser T.Text
  if action == "revoke-session"
    then do
      expectKeys ("targetSessionId" : common) fields
      RevokeSession <$> validated mkSessionReference fields "targetSessionId"
    else do
      expectKeys ("targetCredentialId" : common) fields
      target <- fields JSON..: "targetCredentialId" :: Parser (Maybe T.Text)
      case (action, target) of
        ("add-credential", Nothing) -> pure AddCredential
        ("revoke-all", Nothing) -> pure RevokeAll
        ("request-closure", Nothing) -> pure RequestClosure
        ("cancel-closure", Nothing) -> pure CancelClosure
        ("remove-credential", Just credential) ->
          maybe (fail "invalid target") (pure . RemoveCredential) (mkEntryCredentialId credential)
        _ -> fail "invalid action target"

parseLifecycleCommand :: LifecycleRoute -> JSON.Value -> Parser LifecycleCommand
parseLifecycleCommand selected = JSON.withObject "ProductionLifecycleCommand" $ \fields -> do
  binding <- validated mkBrowserBinding fields "binding"
  case selected of
    StepupIssue -> do
      IssueStepup binding <$> parseLifecycleAction ["binding", "action"] fields
    StepupCredential -> do
      LookupStepup binding <$> validated mkStepupChallenge fields "challenge" <*> parseLifecycleAction ["binding", "challenge", "action", "credentialId", "userHandle"] fields <*> validated mkEntryCredentialId fields "credentialId" <*> validated mkUserHandle fields "userHandle"
    StepupComplete -> do
      CompleteStepup binding <$> validated mkStepupChallenge fields "challenge" <*> parseLifecycleAction ["binding", "challenge", "action", "assertion"] fields <*> (fields JSON..: "assertion" >>= parseTrustedAssertion)
    AddIssue -> do
      expectKeys ["binding", "proof"] fields
      IssueAdd binding <$> validated mkStepupProof fields "proof"
    AddComplete -> do
      expectKeys ["binding", "proof", "challenge", "credential"] fields
      CompleteAdd binding <$> validated mkStepupProof fields "proof" <*> validated mkAddChallenge fields "challenge" <*> (fields JSON..: "credential" >>= parseTrustedRegistration)
    Remove -> do
      expectKeys ["binding", "proof", "targetCredentialId"] fields
      ApplyRemoval binding <$> validated mkStepupProof fields "proof" <*> validated mkEntryCredentialId fields "targetCredentialId"
    Revoke -> do
      expectKeys ["binding", "proof"] fields
      ApplyRevokeAll binding <$> validated mkStepupProof fields "proof"
    RevokeOther -> do
      expectKeys ["binding", "proof", "targetSessionId"] fields
      ApplyRevokeOther binding <$> validated mkStepupProof fields "proof" <*> validated mkSessionReference fields "targetSessionId"
    SubmitClosure -> do
      expectKeys ["binding", "proof", "confirmed"] fields
      confirmed <- fields JSON..: "confirmed"
      if confirmed then ApplyClosure binding <$> validated mkStepupProof fields "proof" else fail "explicit confirmation required"
    CancelClosureRequest -> do
      expectKeys ["binding", "proof"] fields
      ApplyCancelClosure binding <$> validated mkStepupProof fields "proof"

lifecycleApplication :: Maybe EntryRateKey -> EntryKeyRing -> ConnectionUse -> Application
lifecycleApplication rate ring access request respond = withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | not (B.null (rawQueryString request)) = pure (invalidRequest requestId)
      | requestMethod request /= methodPost = pure (methodNotAllowed "POST" requestId)
      | headerValues hContentType request /= ["application/json"] || not (unambiguousFraming request) = pure (invalidRequest requestId)
      | otherwise = case (lifecycleRoute (rawPathInfo request), bearerToken request >>= mkLifecycleToken) of
          (Just selected, Just token) -> do
            body <- readBoundedBody (16 * 1024) request
            case body of
              Left failure -> pure (bodyFailureResponse requestId failure)
              Right bytes -> case decodeStructuredJson bytes >>= either (const (Left InvalidJson)) Right . parseEither (parseLifecycleCommand selected) of
                Left _ -> pure (invalidRequest requestId)
                Right command -> do
                  observed <- getCurrentTime
                  if not (authorizedLifecycleAt observed ring request)
                    then pure (forbidden requestId)
                    else do
                      result <- tryConnectionUse access $ \connection -> do
                        now <- getCurrentTime
                        if authorizedLifecycleAt now ring request then applyLifecycleBudget rate requestId command token connection else pure (forbidden requestId)
                      pure $ case result of
                        PoolUsed response -> response
                        _ -> temporaryFailure requestId
          _ -> pure (unauthenticated requestId)

executeLifecycle :: T.Text -> LifecycleCommand -> LifecycleToken -> Connection -> IO Response
executeLifecycle requestId command token connection = case command of
  IssueStepup binding action ->
    maybe denied (\challenge -> jsonResponse status201 (JSON.object ["challenge" JSON..= stepupChallengeText challenge])) <$> issueStepupChallenge connection token binding action
  LookupStepup binding challenge action credential handle ->
    maybe denied metadataResponse <$> lookupStepupCredential connection token challenge binding action credential handle
  CompleteStepup binding challenge action assertion ->
    maybe denied stepupResponse <$> completeTrustedStepup connection token challenge binding action assertion
  IssueAdd binding proof ->
    maybe denied (\(challenge, handle) -> jsonResponse status201 (JSON.object ["challenge" JSON..= addChallengeText challenge, "userHandle" JSON..= userHandleText handle])) <$> issueAddChallenge connection token proof binding
  CompleteAdd binding proof challenge registration -> do
    accepted <- completeTrustedAdd connection token proof challenge binding registration
    pure (if accepted then emptyResponse status204 else denied)
  ApplyRemoval binding proof credential ->
    maybe denied revokedResponse <$> removeCredential connection token proof binding credential
  ApplyRevokeAll binding proof ->
    maybe denied revokedResponse <$> revokeAllSessions connection token proof binding
  ApplyRevokeOther binding proof reference ->
    maybe denied revokedResponse <$> revokeOtherSession connection token proof binding reference
  ApplyClosure binding proof -> do
    accepted <- submitClosureRequest connection token proof binding
    pure (if accepted then emptyResponse status204 else denied)
  ApplyCancelClosure binding proof -> do
    accepted <- cancelClosureRequest connection token proof binding
    pure (if accepted then emptyResponse status204 else denied)
  where
    denied = unauthenticated requestId
    revokedResponse count = jsonResponse status200 (JSON.object ["revokedSessions" JSON..= count])

stepupResponse :: StepupGrant -> Response
stepupResponse grant =
  jsonResponse
    status201
    ( JSON.object
        [ "accountId" JSON..= UUID.toText (accountUUID (stepupGrantAccount grant)),
          "proof" JSON..= stepupGrantProofText grant,
          "expiresAt" JSON..= formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" (stepupGrantExpiresAt grant)
        ]
    )

isOwnList :: Request -> Bool
isOwnList request = rawPathInfo request `elem` ["/internal/v1/prod-entry/credentials", "/internal/v1/prod-entry/sessions", "/internal/v1/prod-entry/closure"]

ownListApplication :: Maybe EntryRateKey -> EntryKeyRing -> ConnectionUse -> Application
ownListApplication rate ring access request respond = withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | requestMethod request /= methodGet = pure (methodNotAllowed "GET" requestId)
      | not (noRequestBody request) || not (B.null (rawQueryString request)) || any (not . null . (`headerValues` request)) [hContentType, "Idempotency-Key"] = pure (invalidRequest requestId)
      | otherwise = case bearerToken request >>= mkLifecycleToken of
          Nothing -> pure (unauthenticated requestId)
          Just token -> do
            result <- tryConnectionUse access $ \connection -> do
              observed <- getCurrentTime
              if not (authorizedLifecycleAt observed ring request)
                then pure (forbidden requestId)
                else do
                  withEntryBudget rate requestId connection (Just token) Nothing Nothing Nothing $
                    if rawPathInfo request == "/internal/v1/prod-entry/sessions"
                      then maybe (unauthenticated requestId) sessionsResponse <$> listActiveSessions connection token
                      else
                        if rawPathInfo request == "/internal/v1/prod-entry/closure"
                          then maybe (unauthenticated requestId) closureResponse <$> closureStatus connection token
                          else maybe (unauthenticated requestId) listResponse <$> listActiveCredentials connection token
            pure $ case result of
              PoolUsed response -> response
              _ -> temporaryFailure requestId
    closureResponse (state, requested, cancelled) =
      jsonResponse status200 (JSON.object ["status" JSON..= state, "accountRemainsActive" JSON..= True, "requestedAt" JSON..= fmap (formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ") requested, "cancelledAt" JSON..= fmap (formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ") cancelled])
    listResponse rows =
      jsonResponse
        status200
        ( JSON.object
            [ "credentials"
                JSON..= [ JSON.object
                            [ "credentialId" JSON..= credential,
                              "createdAt" JSON..= formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" created,
                              "current" JSON..= current
                            ]
                          | (credential, created, current) <- rows
                        ]
            ]
        )

    sessionsResponse rows =
      jsonResponse
        status200
        ( JSON.object
            [ "sessions"
                JSON..= [ JSON.object
                            [ "sessionId" JSON..= reference,
                              "credentialId" JSON..= credential,
                              "createdAt" JSON..= formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" created,
                              "expiresAt" JSON..= formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" expiry,
                              "current" JSON..= current
                            ]
                          | (reference, credential, created, expiry, current) <- rows
                        ]
            ]
        )

-- Separate committed budget transaction precedes domain invocation. A replay,
-- invalid proof or SQL failure in the domain transaction never refunds it.
withEntryBudget ::
  Maybe EntryRateKey ->
  T.Text ->
  Connection ->
  Maybe LifecycleToken ->
  Maybe BrowserBinding ->
  Maybe EntryCredentialId ->
  Maybe OnboardingGrant ->
  IO Response ->
  IO Response
withEntryBudget rate requestId connection bearer binding credential grant action = do
  accepted <- case rate of
    Nothing -> pure True -- historical disabled/isolated test adapter only
    Just key -> chargeEntryRate connection key bearer binding credential grant
  if accepted then action else pure (failureResponse requestId status429 "rate_limited" True)

applyEntryBudget :: Maybe EntryRateKey -> T.Text -> EntryCommand -> Connection -> IO Response
applyEntryBudget rate requestId command connection = case command of
  IssueOnboard grant binding -> dispatch binding Nothing (Just grant)
  CompleteOnboard grant _ binding registration -> dispatch binding (Just (registrationCredential registration)) (Just grant)
  IssueAuth binding -> dispatch binding Nothing Nothing
  LookupAuth _ binding credential _ -> dispatch binding (Just credential) Nothing
  CompleteAuth _ binding assertion -> dispatch binding (Just (assertionCredential assertion)) Nothing
  PreverifyBudget binding credential -> case rate of
    Nothing -> pure (failureResponse requestId status404 "not_found" False)
    Just key -> do
      accepted <- chargePreverifyRate connection key binding credential
      pure (if accepted then emptyResponse status204 else failureResponse requestId status429 "rate_limited" True)
  where
    dispatch binding credential grant =
      withEntryBudget rate requestId connection Nothing (Just binding) credential grant $
        executeEntryCommand requestId command connection

applyLifecycleBudget :: Maybe EntryRateKey -> T.Text -> LifecycleCommand -> LifecycleToken -> Connection -> IO Response
applyLifecycleBudget rate requestId command token connection =
  let (binding, credential) = case command of
        IssueStepup b _ -> (b, Nothing)
        LookupStepup b _ _ c _ -> (b, Just c)
        CompleteStepup b _ _ assertion -> (b, Just (assertionCredential assertion))
        IssueAdd b _ -> (b, Nothing)
        CompleteAdd b _ _ registration -> (b, Just (registrationCredential registration))
        ApplyRemoval b _ c -> (b, Just c)
        ApplyRevokeAll b _ -> (b, Nothing)
        ApplyRevokeOther b _ _ -> (b, Nothing)
        ApplyClosure b _ -> (b, Nothing)
        ApplyCancelClosure b _ -> (b, Nothing)
   in withEntryBudget rate requestId connection (Just token) (Just binding) credential Nothing $
        executeLifecycle requestId command token connection
