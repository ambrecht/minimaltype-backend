{-# LANGUAGE OverloadedStrings #-}

module Infrastructure.HTTP.HostedIdentity (hostedIdentityApplication) where

import Core.Error (DomainError (InvalidJson))
import Core.Types (accountUUID)
import qualified Data.Aeson as JSON
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Object, Parser, parseEither)
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Set as S
import qualified Data.Text as T
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple (Connection)
import Infrastructure.DB.ConnectionSlot (DatabaseSlot)
import Infrastructure.HTTP.Json (decodeStructuredJson)
import Infrastructure.HTTP.Transport
import Modules.Identity.Hosted
import Network.HTTP.Types
import Network.Wai

data IdentityRequest
  = IssueChallenge Ceremony CeremonyChallenge (Maybe BootstrapToken)
  | RegisterCredential CeremonyChallenge BootstrapToken PasskeyCredential
  | AuthenticateCredential CeremonyChallenge CredentialId Int64 Int64

hostedIdentityApplication :: (Request -> Bool) -> DatabaseSlot -> Application
hostedIdentityApplication accepted authSlot request respond =
  withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | not (accepted request) = pure (failureResponse requestId status403 "forbidden" False)
      | not (B.null (rawQueryString request)) = pure (invalidRequest requestId)
      | otherwise = case rawPathInfo request of
          "/api/v1/alpha/credentials"
            | requestMethod request /= methodGet -> pure (methodNotAllowed "GET" requestId)
            | not (noRequestBody request) -> pure (invalidRequest requestId)
            | otherwise -> withConnectionSlot authSlot requestId (credentialsResponse requestId)
          "/api/v1/alpha/challenge" -> handleMutation requestId parseChallenge
          "/api/v1/alpha/register" -> handleMutation requestId parseRegistration
          "/api/v1/alpha/authenticate" -> handleMutation requestId parseAuthentication
          _ -> pure (failureResponse requestId status404 "not_found" False)
    handleMutation requestId parse
      | requestMethod request /= methodPost = pure (methodNotAllowed "POST" requestId)
      | headerValues hContentType request /= ["application/json"] = pure (invalidRequest requestId)
      | otherwise = do
          body <- readBoundedBody 16384 request
          case body of
            Left failure -> pure (bodyFailureResponse requestId failure)
            Right bytes ->
              case decodeStructuredJson bytes >>= either (const (Left InvalidJson)) Right . parseEither parse of
                Left _ -> pure (invalidRequest requestId)
                Right command -> withConnectionSlot authSlot requestId (executeCommand requestId command)

parseChallenge :: JSON.Value -> Parser IdentityRequest
parseChallenge = JSON.withObject "ChallengeRequest" $ \fields -> do
  purpose <- fields JSON..: "purpose" :: Parser T.Text
  presented <- parseChallengeField fields
  case purpose of
    "register" -> do
      expectKeys ["purpose", "challenge", "bootstrapToken"] fields
      IssueChallenge Registration presented . Just <$> parseBootstrapField fields
    "authenticate" -> do
      expectKeys ["purpose", "challenge"] fields
      pure (IssueChallenge Authentication presented Nothing)
    _ -> fail "purpose"

parseRegistration :: JSON.Value -> Parser IdentityRequest
parseRegistration = JSON.withObject "RegistrationRequest" $ \fields -> do
  expectKeys ["challenge", "bootstrapToken", "credential"] fields
  challenge <- parseChallengeField fields
  bootstrap <- parseBootstrapField fields
  credential <- fields JSON..: "credential" >>= parseCredential
  pure (RegisterCredential challenge bootstrap credential)

parseCredential :: JSON.Value -> Parser PasskeyCredential
parseCredential = JSON.withObject "PasskeyCredential" $ \fields -> do
  expectKeys ["id", "publicKey", "counter", "transports"] fields
  identifier <- fields JSON..: "id"
  key <- fields JSON..: "publicKey"
  counter <- fields JSON..: "counter"
  transports <- fields JSON..: "transports"
  maybe (fail "credential") pure (mkPasskeyCredential identifier key counter transports)

parseAuthentication :: JSON.Value -> Parser IdentityRequest
parseAuthentication = JSON.withObject "AuthenticationRequest" $ \fields -> do
  expectKeys ["challenge", "credentialId", "previousCounter", "newCounter"] fields
  challenge <- parseChallengeField fields
  identifier <- fields JSON..: "credentialId" >>= maybe (fail "credential identifier") pure . mkCredentialId
  previous <- fields JSON..: "previousCounter"
  next <- fields JSON..: "newCounter"
  if validCounter previous && validCounter next
    then pure (AuthenticateCredential challenge identifier previous next)
    else fail "counter"

parseChallengeField :: Object -> Parser CeremonyChallenge
parseChallengeField fields =
  fields JSON..: "challenge" >>= maybe (fail "challenge") pure . mkCeremonyChallenge

parseBootstrapField :: Object -> Parser BootstrapToken
parseBootstrapField fields =
  fields JSON..: "bootstrapToken" >>= maybe (fail "bootstrap") pure . mkBootstrapToken

expectKeys :: [JSON.Key] -> Object -> Parser ()
expectKeys keys fields =
  if S.fromList keys == S.fromList (KM.keys fields)
    then pure ()
    else fail "unexpected fields"

executeCommand :: T.Text -> IdentityRequest -> Connection -> IO Response
executeCommand requestId command connection = case command of
  IssueChallenge ceremony challenge bootstrap -> do
    issued <- issueCeremonyChallenge connection ceremony challenge bootstrap
    pure (if issued then emptyResponse status201 else unauthenticated requestId)
  RegisterCredential challenge bootstrap credential ->
    grantResponse requestId <$> registerVerifiedCredential connection challenge bootstrap credential
  AuthenticateCredential challenge credential previous next ->
    grantResponse requestId <$> authenticateVerifiedCredential connection challenge credential previous next

credentialsResponse :: T.Text -> Connection -> IO Response
credentialsResponse requestId connection = do
  credentials <- loadOwnerCredentials connection
  pure $ case credentials of
    Nothing -> temporaryFailure requestId
    Just (OwnerCredentials owner keys) ->
      jsonResponse status200 $
        JSON.object ["ownerId" JSON..= UUID.toText (accountUUID owner), "credentials" JSON..= map credentialValue keys]

credentialValue :: PasskeyCredential -> JSON.Value
credentialValue credential =
  JSON.object
    [ "id" JSON..= credentialIdText credential,
      "publicKey" JSON..= credentialKeyText credential,
      "counter" JSON..= credentialCounter credential,
      "transports" JSON..= credentialTransports credential
    ]

grantResponse :: T.Text -> Maybe HostedGrant -> Response
grantResponse requestId grant = case grant of
  Nothing -> unauthenticated requestId
  Just (HostedGrant owner token expiry) ->
    jsonResponse status200 $
      JSON.object
        [ "accountId" JSON..= UUID.toText (accountUUID owner),
          "accessToken" JSON..= token,
          "expiresAt" JSON..= formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" expiry
        ]
