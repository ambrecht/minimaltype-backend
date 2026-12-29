{-# LANGUAGE OverloadedStrings #-}

-- Isolated private-backend transport. The browser BFF is not this API.
module Infrastructure.HTTP.Identity (identityApplication) where

import Control.Concurrent.MVar
import Control.Exception (Handler (..), catches, finally, mask)
import Core.Types (accountUUID)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as BL
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUID
import Database.PostgreSQL.Simple (Connection, FormatError, QueryError, ResultError, SqlError)
import Infrastructure.HTTP.Json (decodeSingleStringField)
import Modules.Identity.Context (authenticate, revokeToken)
import Modules.Identity.Login
import Modules.Identity.Token (RateLimitSecret, fingerprintPresentedToken)
import Network.HTTP.Types
import Network.Socket (SockAddr (..), tupleToHostAddress)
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
identityApplication expectedHost identityConnection rateSecret deliver request respond = do
  requestId <- UUID.toText <$> UUID.nextRandom
  response <-
    routeIdentity expectedHost identityConnection rateSecret deliver request requestId
      `catches` [ Handler (storageFailure requestId :: SqlError -> IO Response),
                  Handler (storageFailure requestId :: IdentityStorageFailure -> IO Response),
                  Handler (storageFailure requestId :: FormatError -> IO Response),
                  Handler (storageFailure requestId :: QueryError -> IO Response),
                  Handler (storageFailure requestId :: ResultError -> IO Response),
                  Handler (storageFailure requestId :: IOError -> IO Response)
                ]
  respond response

storageFailure :: T.Text -> failure -> IO Response
storageFailure requestId _ = pure (temporaryFailure requestId)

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
      pure (mapResponseHeaders (("Allow", "POST") :) (failureResponse requestId status405 "validation_error" False))
  | otherwise =
      case rawPathInfo request of
        "/api/v1/auth/login/request" ->
          withStringField request requestId "email" $ \email ->
            withIdentityConnection identityConnection requestId $ \connection ->
              issueLogin connection rateSecret deliver requestId email
        "/api/v1/auth/login/redeem" ->
          withStringField request requestId "token" $ \token ->
            withIdentityConnection identityConnection requestId $ \connection ->
              redeemLogin connection requestId token
        "/api/v1/auth/logout" ->
          logoutIdentity identityConnection request requestId
        _ -> pure (failureResponse requestId status404 "not_found" False)

-- The only accepted peer is the local laboratory's IPv4 loopback interface.
-- Never use a user-supplied forwarding or Origin header as an identity signal.
-- A future production BFF service-auth boundary is a separate release gate.
isPrivateLoopbackRequest :: B.ByteString -> Request -> Bool
isPrivateLoopbackRequest expectedHost request =
  isLoopbackPeer (remoteHost request)
    && headerValues "Host" request == [expectedHost]
    && all (\header -> null (headerValues header request)) forbiddenHeaders
  where
    isLoopbackPeer (SockAddrInet _ address) = address == tupleToHostAddress (127, 0, 0, 1)
    isLoopbackPeer _ = False
    forbiddenHeaders =
      [ "Origin",
        "Cookie",
        "Sec-Fetch-Site",
        "Sec-Fetch-Mode",
        "Sec-Fetch-Dest",
        "Forwarded",
        "X-Forwarded-Host",
        "X-Forwarded-Proto",
        "X-Forwarded-For",
        "X-Real-IP"
      ]

headerValues :: HeaderName -> Request -> [B.ByteString]
headerValues name request = [value | (header, value) <- requestHeaders request, header == name]

-- Do not block a second request on the single connection. Mask the slot
-- acquisition and restore cancellation within the action; always release it.
withIdentityConnection :: MVar Connection -> T.Text -> (Connection -> IO Response) -> IO Response
withIdentityConnection slot requestId action = mask $ \restore -> do
  connection <- tryTakeMVar slot
  case connection of
    Nothing -> pure (temporaryFailure requestId)
    Just available -> restore (action available) `finally` putMVar slot available

withStringField :: Request -> T.Text -> T.Text -> (T.Text -> IO Response) -> IO Response
withStringField request requestId field action
  | headerValues hContentType request /= ["application/json"] =
      pure (invalidRequest requestId)
  | otherwise = do
      body <- readBoundedBody request
      case body of
        Nothing -> pure (mapResponseHeaders (("Connection", "close") :) (failureResponse requestId status413 "text_too_large" False))
        Just bytes ->
          case decodeSingleStringField field bytes of
            Left _ -> pure (invalidRequest requestId)
            Right value -> action value

-- The cap is applied both to a declared Content-Length and to actual chunks.
-- This also covers chunked transfer without allocating an unbounded body.
readBoundedBody :: Request -> IO (Maybe B.ByteString)
readBoundedBody request =
  case requestBodyLength request of
    KnownLength lengthBytes | lengthBytes > 4096 -> pure Nothing
    _ -> accumulate 4096 []
  where
    accumulate remaining chunks = do
      chunk <- getRequestBodyChunk request
      if B.null chunk
        then pure (Just (B.concat (reverse chunks)))
        else
          if B.length chunk > remaining
            then pure Nothing
            else accumulate (remaining - B.length chunk) (chunk : chunks)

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
  body <- readBoundedBody request
  case body of
    Nothing -> pure (mapResponseHeaders (("Connection", "close") :) (failureResponse requestId status413 "text_too_large" False))
    Just bytes | not (B.null bytes) -> pure (invalidRequest requestId)
    Just _ ->
      case bearerToken request of
        Nothing -> pure (unauthenticated requestId)
        Just token ->
          withIdentityConnection slot requestId $ \connection -> do
            authenticated <- authenticate connection token
            case authenticated of
              Nothing -> pure (unauthenticated requestId)
              Just _ -> do
                revoked <- revokeToken connection token
                pure $ if revoked then emptyResponse status204 else unauthenticated requestId

bearerToken :: Request -> Maybe T.Text
bearerToken request = do
  bytes <- case headerValues hAuthorization request of
    [value] -> B.stripPrefix "Bearer " value
    _ -> Nothing
  token <- either (const Nothing) Just (TE.decodeUtf8' bytes)
  _ <- fingerprintPresentedToken token
  pure token

invalidRequest, unauthenticated, temporaryFailure :: T.Text -> Response
invalidRequest requestId = failureResponse requestId status400 "validation_error" False
unauthenticated requestId = failureResponse requestId status401 "unauthenticated" False
temporaryFailure requestId = failureResponse requestId status503 "temporarily_unavailable" True

failureResponse :: T.Text -> Status -> T.Text -> Bool -> Response
failureResponse requestId status reason retryable =
  jsonResponse status (JSON.object ["error" JSON..= reason, "requestId" JSON..= requestId, "retryable" JSON..= retryable])

securityHeaders :: ResponseHeaders
securityHeaders = [("Cache-Control", "no-store"), ("Referrer-Policy", "no-referrer"), ("X-Content-Type-Options", "nosniff")]

jsonResponse :: Status -> JSON.Value -> Response
jsonResponse status value = responseLBS status ((hContentType, "application/json") : securityHeaders) (JSON.encode value)

emptyResponse :: Status -> Response
emptyResponse status = responseLBS status securityHeaders BL.empty
