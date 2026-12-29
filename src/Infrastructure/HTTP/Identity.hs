{-# LANGUAGE OverloadedStrings #-}

-- Isolated private-backend transport. The browser BFF is not this API.
module Infrastructure.HTTP.Identity (identityApplication) where

import Control.Concurrent.MVar
import Core.Types (accountUUID)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.Text as T
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple (Connection)
import Infrastructure.HTTP.Json (decodeSingleStringField)
import Infrastructure.HTTP.Transport
import Modules.Identity.Context (authenticate, revokeToken)
import Modules.Identity.Login
import Modules.Identity.Token (RateLimitSecret)
import Network.HTTP.Types
import Network.Wai

-- One explicitly provided, dedicated identity connection in this laboratory.
-- No connection is opened per request, and a busy slot fails rather than queues.
-- The delivery function is injected; no actual mail service is configured here.
identityApplication ::
  B.ByteString ->
  MVar Connection ->
  RateLimitSecret ->
  (ChallengeDelivery -> IO ()) ->
  Application
identityApplication expectedHost identityConnection rateSecret deliver request respond =
  withRequestId (routeIdentity expectedHost identityConnection rateSecret deliver request) >>= respond

routeIdentity ::
  B.ByteString ->
  MVar Connection ->
  RateLimitSecret ->
  (ChallengeDelivery -> IO ()) ->
  Request ->
  T.Text ->
  IO Response
routeIdentity expectedHost identityConnection rateSecret deliver request requestId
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
            withConnectionSlot identityConnection requestId $ \connection ->
              issueLogin connection rateSecret deliver requestId email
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

issueLogin :: Connection -> RateLimitSecret -> (ChallengeDelivery -> IO ()) -> T.Text -> T.Text -> IO Response
issueLogin connection rateSecret deliver requestId email = do
  -- All admitted requests in this isolated backend originate at the fixed
  -- local service, not an untrusted forwarded client address.
  outcome <- requestMagicLink connection rateSecret "laboratory-loopback" email
  case outcome of
    Left _ -> pure (invalidRequest requestId)
    Right delivery -> do
      mapM_ deliver delivery
      -- Known, unknown and rate-limited valid email addresses share the exact
      -- status/body. A real delivery queue/timing policy is not implemented.
      pure (emptyResponse status202)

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

logoutIdentity :: MVar Connection -> Request -> T.Text -> IO Response
logoutIdentity slot request requestId = do
  body <- readBoundedBody 4096 request
  case body of
    Left failure -> pure (bodyFailureResponse requestId failure)
    Right bytes | not (B.null bytes) -> pure (invalidRequest requestId)
    Right _ ->
      case bearerToken request of
        Nothing -> pure (unauthenticated requestId)
        Just token ->
          withConnectionSlot slot requestId $ \connection -> do
            authenticated <- authenticate connection token
            case authenticated of
              Nothing -> pure (unauthenticated requestId)
              Just _ -> do
                revoked <- revokeToken connection token
                pure $ if revoked then emptyResponse status204 else unauthenticated requestId
