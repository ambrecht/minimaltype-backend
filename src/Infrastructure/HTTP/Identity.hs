{-# LANGUAGE OverloadedStrings #-}

-- Isolated private-backend transport. The browser BFF is not this API.
module Infrastructure.HTTP.Identity (identityApplication, hostedLogoutApplication) where

import Control.Concurrent.MVar
import Core.Types (accountUUID)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.Text as T
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple (Connection)
import Infrastructure.DB.ConnectionSlot (DatabaseSlot, tryUseConnection)
import Infrastructure.HTTP.Json (decodeSingleStringField)
import Infrastructure.HTTP.Transport
import Modules.Identity.Context (AccountContext, accountId, authenticate, authenticateHosted, revokeHostedToken, revokeToken)
import Modules.Identity.Login
import Modules.Identity.Token (RateLimitSecret)
import Network.HTTP.Types
import Network.Wai
import System.Timeout (timeout)

-- One explicitly provided, dedicated identity connection in this laboratory.
-- The role connection is reused or reconnected after failure; busy refuses.
-- The delivery function is injected; no actual mail service is configured here.
identityApplication ::
  B.ByteString ->
  DatabaseSlot ->
  RateLimitSecret ->
  MVar () ->
  (ChallengeDelivery -> IO ()) ->
  Application
identityApplication expectedHost identityConnection rateSecret deliverySlot deliver request respond =
  withRequestId (routeIdentity expectedHost identityConnection rateSecret deliverySlot deliver request)
    >>= respond . closeRejectedBody request

routeIdentity ::
  B.ByteString ->
  DatabaseSlot ->
  RateLimitSecret ->
  MVar () ->
  (ChallengeDelivery -> IO ()) ->
  Request ->
  T.Text ->
  IO Response
routeIdentity expectedHost identityConnection rateSecret deliverySlot deliver request requestId
  | not (isPrivateLoopbackRequest expectedHost request) =
      pure (failureResponse requestId status403 "forbidden" False)
  | not (B.null (rawQueryString request)) =
      pure (invalidRequest requestId)
  | requestMethod request /= methodPost =
      pure (methodNotAllowed "POST" requestId)
  | otherwise =
      case rawPathInfo request of
        "/api/v1/auth/login/request" ->
          withStringField request requestId "email" $ \email ->
            issueLogin identityConnection rateSecret deliverySlot deliver requestId email
        "/api/v1/auth/login/redeem" ->
          withStringField request requestId "token" $ \token ->
            withConnectionSlot identityConnection requestId $ \connection ->
              redeemLogin connection requestId token
        "/api/v1/auth/logout" ->
          logoutIdentity identityConnection request requestId
        _ -> pure (failureResponse requestId status404 "not_found" False)

withStringField :: Request -> T.Text -> T.Text -> (T.Text -> IO Response) -> IO Response
withStringField request requestId field action
  | headerValues hContentType request /= ["application/json"] =
      pure (invalidRequest requestId)
  | otherwise = do
      body <- readBoundedBody 4096 request
      case body of
        Left failure -> pure (bodyFailureResponse requestId failure)
        Right bytes ->
          case decodeSingleStringField field bytes of
            Left _ -> pure (invalidRequest requestId)
            Right value -> action value

issueLogin ::
  DatabaseSlot ->
  RateLimitSecret ->
  MVar () ->
  (ChallengeDelivery -> IO ()) ->
  T.Text ->
  T.Text ->
  IO Response
issueLogin identityConnection rateSecret deliverySlot deliver requestId email = do
  -- Reserve the separate delivery slot before admission. A busy delivery
  -- does not debit the DB rate budget, issue a challenge, or queue work.
  accepted <- tryUseSlot deliverySlot $ \() -> do
    outcome <- tryUseConnection identityConnection $ \connection ->
      requestMagicLink connection rateSecret "laboratory-loopback" email
    -- The challenge/admission transaction is committed and the DB connection
    -- released before the delivery callback runs, even on failure.
    case outcome of
      Nothing -> pure (temporaryFailure requestId)
      Just (Left _) -> pure (invalidRequest requestId)
      Just (Right Nothing) -> pure (emptyResponse status202)
      Just (Right (Just delivery)) -> do
        delivered <- timeout 2000000 (deliver delivery)
        -- Ambiguous delivery is a temporary failure; committed rate budget
        -- is retained and a client must not automatically loop.
        pure (maybe (temporaryFailure requestId) (const (emptyResponse status202)) delivered)
  pure (maybe (temporaryFailure requestId) id accepted)

redeemLogin :: Connection -> T.Text -> T.Text -> IO Response
redeemLogin connection requestId token
  | T.length token < 43 || T.length token > 128 || not (T.all isTokenCharacter token) =
      pure (invalidRequest requestId)
  | otherwise = do
      grant <- redeemMagicLink connection token
      pure $ case grant of
        Nothing -> unauthenticated requestId
        Just verified -> jsonResponse status200 (grantJson verified)
  where
    isTokenCharacter character =
      (character >= 'A' && character <= 'Z')
        || (character >= 'a' && character <= 'z')
        || (character >= '0' && character <= '9')
        || character == '-'
        || character == '_'

-- The opaque bearer is confined to the private backend response. The web BFF
-- must consume it server-side and issue a host-only HttpOnly Secure cookie.
grantJson :: SessionGrant -> JSON.Value
grantJson grant =
  JSON.object
    [ "accountId" JSON..= UUID.toText (accountUUID (grantAccount grant)),
      "accessToken" JSON..= grantAccessToken grant,
      "expiresAt" JSON..= formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" (grantExpiresAt grant)
    ]

logoutIdentity :: DatabaseSlot -> Request -> T.Text -> IO Response
logoutIdentity = logoutUsing authenticate revokeToken

hostedLogoutApplication :: (Request -> Bool) -> DatabaseSlot -> Application
hostedLogoutApplication accepted slot request respond =
  withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | not (accepted request) = pure (failureResponse requestId status403 "forbidden" False)
      | requestMethod request /= methodPost = pure (methodNotAllowed "POST" requestId)
      | not (B.null (rawQueryString request)) = pure (invalidRequest requestId)
      | otherwise = logoutUsing authenticateHosted revokeHostedToken slot request requestId

logoutUsing :: (Connection -> T.Text -> IO (Maybe AccountContext)) -> (Connection -> T.Text -> IO Bool) -> DatabaseSlot -> Request -> T.Text -> IO Response
logoutUsing verify revoke slot request requestId = do
  body <- readBoundedBody 4096 request
  case body of
    Left failure -> pure (bodyFailureResponse requestId failure)
    Right bytes | not (B.null bytes) -> pure (invalidRequest requestId)
    Right _ ->
      case bearerToken request of
        Nothing -> pure (unauthenticated requestId)
        Just token ->
          withConnectionSlot slot requestId $ \connection -> do
            authenticated <- verify connection token
            case authenticated of
              Nothing -> pure (unauthenticated requestId)
              Just context ->
                case canonicalExpectedAccount request of
                  Nothing -> pure (invalidRequest requestId)
                  Just expected
                    | expected /= accountId context ->
                        pure (failureResponse requestId status403 "forbidden" False)
                    | otherwise -> do
                        revoked <- revoke connection token
                        pure $ if revoked then emptyResponse status204 else unauthenticated requestId
