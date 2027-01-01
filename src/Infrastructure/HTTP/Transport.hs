{-# LANGUAGE OverloadedStrings #-}

-- Shared concrete private-lab HTTP resource and response rules.
module Infrastructure.HTTP.Transport
  ( withRequestId,
    isPrivateLoopbackRequest,
    headerValues,
    bearerToken,
    canonicalExpectedAccount,
    singleTextHeader,
    tryUseSlot,
    Admission,
    AdmissionStats (..),
    newAdmission,
    newObservedAdmission,
    withResponseAdmission,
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
    privateNdjsonResponse,
    methodNotAllowed,
    noRequestBody,
    closeRejectedBody,
  )
where

import Control.Concurrent.MVar
import Control.Exception (Handler (..), catches, finally, mask)
import Core.Types (AccountId, accountUUID, mkAccountId)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as BL
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUID
import Database.PostgreSQL.Simple (Connection, FormatError, QueryError, ResultError, SqlError)
import Infrastructure.DB.ConnectionSlot (DatabaseSlot, tryUseConnection)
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

singleTextHeader :: HeaderName -> Request -> Maybe T.Text
singleTextHeader header request = case headerValues header request of
  [value] -> either (const Nothing) Just (TE.decodeUtf8' value)
  _ -> Nothing

canonicalExpectedAccount :: Request -> Maybe AccountId
canonicalExpectedAccount request = do
  candidate <- singleTextHeader "X-Expected-Account" request
  account <- mkAccountId candidate
  if UUID.toText (accountUUID account) == candidate then Just account else Nothing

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

-- Concrete application-lane admission: the permit covers request handling
-- AND the WAI response callback, not just construction of a lazy Response.
-- A full lane refuses immediately; it does not queue a resource waiter.
-- Aggregate-only opt-in observer for isolated workload measurement. The
-- existing runtime creates unobserved admissions and does not emit metrics.
data AdmissionStats = AdmissionStats
  { configuredPermits :: !Int,
    activePermits :: !Int,
    peakPermits :: !Int,
    totalAdmitted :: !Integer,
    totalRefused :: !Integer
  }
  deriving (Eq, Show)

data AdmissionState = AdmissionState !Int !(Maybe AdmissionStats)

newtype Admission = Admission (MVar AdmissionState)

newAdmission :: Int -> IO Admission
newAdmission limit = Admission <$> newMVar (AdmissionState (max 0 limit) Nothing)

newObservedAdmission :: Int -> IO (Admission, IO AdmissionStats)
newObservedAdmission limit = do
  let bounded = max 0 limit
  state <- newMVar (AdmissionState bounded (Just (AdmissionStats bounded 0 0 0 0)))
  let snapshot = do
        AdmissionState _ observed <- readMVar state
        maybe (fail "missing admission observation") pure observed
  pure (Admission state, snapshot)

withResponseAdmission :: Admission -> Application -> Application
withResponseAdmission (Admission permits) application request respond =
  mask $ \restore -> do
    admitted <- modifyMVar permits $ \(AdmissionState available observed) -> do
      let admitted = available > 0
          next
            | admitted = AdmissionState (available - 1) (strictUpdate admit observed)
            | otherwise = AdmissionState available (strictUpdate refuse observed)
      next `seq` pure (next, admitted)
    if admitted
      then
        restore (application request respond)
          `finally` modifyMVar_
            permits
            ( \(AdmissionState available observed) -> do
                let next = AdmissionState (available + 1) (strictUpdate release observed)
                next `seq` pure next
            )
      else restore $ do
        response <- withRequestId (pure . temporaryFailure)
        respond (mapResponseHeaders (("Connection", "close") :) response)
  where
    -- Force opt-in counters at the admission mutation, not at a later
    -- metrics read; measurements must not accumulate deferred work.
    strictUpdate _ Nothing = Nothing
    strictUpdate update (Just observed) = let next = update observed in next `seq` Just next
    admit stats =
      let active = activePermits stats + 1
       in stats {activePermits = active, peakPermits = max active (peakPermits stats), totalAdmitted = totalAdmitted stats + 1}
    refuse stats = stats {totalRefused = totalRefused stats + 1}
    release stats = stats {activePermits = activePermits stats - 1}

withConnectionSlot :: DatabaseSlot -> T.Text -> (Connection -> IO Response) -> IO Response
withConnectionSlot slot requestId action =
  maybe (temporaryFailure requestId) id <$> tryUseConnection slot action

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

-- Early rejection must not drain a potentially unbounded unread body
-- or reuse that connection. The same guard protects every private route.
closeRejectedBody :: Request -> Response -> Response
closeRejectedBody request response
  | statusCode (responseStatus response) >= 400 && not (noRequestBody request) =
      mapResponseHeaders closeHeader response
  | otherwise = response
  where
    closeHeader headers = ("Connection", "close") : filter ((/= "Connection") . fst) headers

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

-- Private artifact response, never a public path or caller-chosen filename.
privateNdjsonResponse :: FilePath -> Response
privateNdjsonResponse path =
  responseFile
    status200
    ((hContentType, "application/x-ndjson; charset=utf-8") : ("Content-Disposition", "attachment; filename=\"minimaltype-account-export.ndjson\"") : securityHeaders)
    path
    Nothing
