{-# LANGUAGE OverloadedStrings #-}

-- Shared concrete private-lab HTTP resource and response rules.
module Infrastructure.HTTP.Transport
  ( withRequestId,
    isPrivateLoopbackRequest,
    headerValues,
    bearerToken,
    tryUseSlot,
    withConnectionSlot,
    BodyFailure (..),
    readBoundedBody,
    bodyFailureResponse,
    invalidRequest,
    unauthenticated,
    temporaryFailure,
    failureResponse,
    jsonResponse,
    emptyResponse,
    methodNotAllowed,
    noRequestBody,
  )
where

import Control.Concurrent.MVar
import Control.Exception (Handler (..), catches, finally, mask)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as BL
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUID
import Database.PostgreSQL.Simple (Connection, FormatError, QueryError, ResultError, SqlError)
import Modules.Identity.Login (IdentityStorageFailure)
import Modules.Identity.Token (fingerprintPresentedToken)
import Network.HTTP.Types
import Network.Socket (SockAddr (..), tupleToHostAddress)
import Network.Wai
import System.Timeout (timeout)

withRequestId :: (T.Text -> IO Response) -> IO Response
withRequestId route = do
  requestId <- UUID.toText <$> UUID.nextRandom
  route requestId
    `catches` [ Handler (storageFailure requestId :: SqlError -> IO Response),
                Handler (storageFailure requestId :: IdentityStorageFailure -> IO Response),
                Handler (storageFailure requestId :: FormatError -> IO Response),
                Handler (storageFailure requestId :: QueryError -> IO Response),
                Handler (storageFailure requestId :: ResultError -> IO Response),
                Handler (storageFailure requestId :: IOError -> IO Response)
              ]

storageFailure :: T.Text -> failure -> IO Response
storageFailure requestId _ = pure (temporaryFailure requestId)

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
headerValues name request =
  [value | (header, value) <- requestHeaders request, header == name]

bearerToken :: Request -> Maybe T.Text
bearerToken request = do
  bytes <- case headerValues hAuthorization request of
    [value] -> B.stripPrefix "Bearer " value
    _ -> Nothing
  token <- either (const Nothing) Just (TE.decodeUtf8' bytes)
  _ <- fingerprintPresentedToken token
  pure token

-- Bounded acquisition. The resource is always released, including cancellation.
tryUseSlot :: MVar resource -> (resource -> IO result) -> IO (Maybe result)
tryUseSlot slot action = mask $ \restore -> do
  available <- tryTakeMVar slot
  case available of
    Nothing -> pure Nothing
    Just resource -> Just <$> (restore (action resource) `finally` putMVar slot resource)

withConnectionSlot :: MVar Connection -> T.Text -> (Connection -> IO Response) -> IO Response
withConnectionSlot slot requestId action =
  maybe (temporaryFailure requestId) id <$> tryUseSlot slot action

data BodyFailure = BodyTooLarge | BodyTimedOut

-- Bound received bytes and elapsed read time; never accumulate unbounded chunks.
-- This is a per-admitted-request cap; the caller must bound parallel admission.
readBoundedBody :: Int -> Request -> IO (Either BodyFailure B.ByteString)
readBoundedBody maxBytes request =
  case requestBodyLength request of
    KnownLength lengthBytes | lengthBytes > fromIntegral maxBytes -> pure (Left BodyTooLarge)
    _ -> do
      result <- timeout 4000000 (accumulate maxBytes [])
      pure (maybe (Left BodyTimedOut) id result)
  where
    accumulate remaining chunks = do
      chunk <- getRequestBodyChunk request
      if B.null chunk
        then pure (Right (B.concat (reverse chunks)))
        else
          if B.length chunk > remaining
            then pure (Left BodyTooLarge)
            else accumulate (remaining - B.length chunk) (chunk : chunks)

noRequestBody :: Request -> Bool
noRequestBody request = case requestBodyLength request of
  KnownLength 0 -> True
  _ -> False

bodyFailureResponse :: T.Text -> BodyFailure -> Response
bodyFailureResponse requestId failure =
  mapResponseHeaders (("Connection", "close") :) response
  where
    response = case failure of
      BodyTooLarge -> failureResponse requestId status413 "text_too_large" False
      BodyTimedOut -> temporaryFailure requestId

invalidRequest, unauthenticated, temporaryFailure :: T.Text -> Response
invalidRequest requestId = failureResponse requestId status400 "validation_error" False
unauthenticated requestId = failureResponse requestId status401 "unauthenticated" False
temporaryFailure requestId = failureResponse requestId status503 "temporarily_unavailable" True

methodNotAllowed :: B.ByteString -> T.Text -> Response
methodNotAllowed allowed requestId =
  mapResponseHeaders
    (("Allow", allowed) :)
    (failureResponse requestId status405 "validation_error" False)

failureResponse :: T.Text -> Status -> T.Text -> Bool -> Response
failureResponse requestId status reason retryable =
  jsonResponse
    status
    ( JSON.object
        ["error" JSON..= reason, "requestId" JSON..= requestId, "retryable" JSON..= retryable]
    )

securityHeaders :: ResponseHeaders
securityHeaders =
  [("Cache-Control", "no-store"), ("Referrer-Policy", "no-referrer"), ("X-Content-Type-Options", "nosniff")]

jsonResponse :: Status -> JSON.Value -> Response
jsonResponse status value =
  responseLBS status ((hContentType, "application/json") : securityHeaders) (JSON.encode value)

emptyResponse :: Status -> Response
emptyResponse status = responseLBS status securityHeaders BL.empty
