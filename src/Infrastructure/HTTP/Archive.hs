{-# LANGUAGE OverloadedStrings #-}

module Infrastructure.HTTP.Archive (archiveApplication) where

import Control.Concurrent.MVar (MVar)
import Core.Error
import Core.Types
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple (Connection)
import Infrastructure.HTTP.Json (decodeArchiveRequest)
import Infrastructure.HTTP.Transport
import Modules.Entitlements.Policy (ActiveEntitlement (..))
import Modules.Identity.Account
import Modules.Identity.Context
import Modules.Writing.Contract.V1
import Modules.Writing.PostgreSQL
import Modules.Writing.ReadPostgreSQL
import Network.HTTP.Types
import Network.Wai

archiveApplication :: B.ByteString -> MVar Connection -> MVar Connection -> Application
archiveApplication expectedHost authSlot archiveSlot request respond =
  withRequestId (routeArchive expectedHost authSlot archiveSlot request)
    >>= respond . closeRejectedUpload request

-- On an early rejection we intentionally did not consume the request body.
-- Do not keep such a connection around for pipelining or arbitrary draining.
closeRejectedUpload :: Request -> Response -> Response
closeRejectedUpload request response
  | statusCode (responseStatus response) >= 400 && not (noRequestBody request) =
      mapResponseHeaders closeHeader response
  | otherwise = response
  where
    closeHeader headers = ("Connection", "close") : filter ((/= "Connection") . fst) headers

routeArchive :: B.ByteString -> MVar Connection -> MVar Connection -> Request -> T.Text -> IO Response
routeArchive expectedHost authSlot archiveSlot request requestId
  | not (isPrivateLoopbackRequest expectedHost request) =
      pure (failureResponse requestId status403 "forbidden" False)
  | not (B.null (rawQueryString request)) = pure (invalidRequest requestId)
  | otherwise = case (requestMethod request, rawPathInfo request) of
      ("GET", "/api/v1/account") ->
        withVerifiedAccount authSlot request requestId $ \context ->
          withConnectionSlot archiveSlot requestId (accountResponse context request requestId)
      ("POST", "/api/v1/sessions") ->
        withVerifiedExpectedAccount authSlot request requestId $ \context expected ->
          withConnectionSlot archiveSlot requestId (archiveResponse context expected request requestId)
      ("GET", path)
        | Just segment <- B.stripPrefix "/api/v1/sessions/" path ->
            withVerifiedExpectedAccount authSlot request requestId $ \context expected ->
              withConnectionSlot archiveSlot requestId (sessionResponse context expected request requestId segment)
      _ -> pure (failureResponse requestId status404 "not_found" False)

-- Authenticate on the narrow auth connection; release before acquiring the
-- archive slot or reading a large body. The domain service revalidates the
-- context under the account lock, including logout while reading the body.
withVerifiedAccount ::
  MVar Connection -> Request -> T.Text -> (AccountContext -> IO Response) -> IO Response
withVerifiedAccount authSlot request requestId action =
  case bearerToken request of
    Nothing -> pure (unauthenticated requestId)
    Just token -> do
      verification <- tryUseSlot authSlot (\connection -> authenticate connection token)
      case verification of
        Nothing -> pure (temporaryFailure requestId)
        Just Nothing -> pure (unauthenticated requestId)
        Just (Just context) -> action context

withVerifiedExpectedAccount ::
  MVar Connection ->
  Request ->
  T.Text ->
  (AccountContext -> AccountId -> IO Response) ->
  IO Response
withVerifiedExpectedAccount authSlot request requestId action =
  withVerifiedAccount authSlot request requestId $ \context ->
    case canonicalAccountHeader request of
      Nothing -> pure (invalidRequest requestId)
      Just expected
        | expected /= accountId context -> pure (failureResponse requestId status403 "forbidden" False)
        | otherwise -> action context expected

canonicalAccountHeader :: Request -> Maybe AccountId
canonicalAccountHeader request = do
  candidate <- singleTextHeader "X-Expected-Account" request
  account <- mkAccountId candidate
  if UUID.toText (accountUUID account) == candidate then Just account else Nothing

singleTextHeader :: HeaderName -> Request -> Maybe T.Text
singleTextHeader header request = case headerValues header request of
  [value] -> either (const Nothing) Just (TE.decodeUtf8' value)
  _ -> Nothing

accountResponse :: AccountContext -> Request -> T.Text -> Connection -> IO Response
accountResponse context request requestId connection
  | not (noRequestBody request) = pure (invalidRequest requestId)
  | otherwise = do
      result <- loadAccountSummary connection context
      pure (either (domainErrorResponse requestId) (jsonResponse status200 . accountValue) result)

accountValue :: AccountSummary -> JSON.Value
accountValue summary =
  JSON.object
    [ "accountId" JSON..= UUID.toText (accountUUID (summaryAccount summary)),
      "sessionExpiresAt" JSON..= formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" (summarySessionExpiry summary),
      "entitlements" JSON..= map entitlementName (summaryEntitlements summary)
    ]
  where
    entitlementName :: ActiveEntitlement -> T.Text
    entitlementName CloudSync = "cloud_sync"
    entitlementName LivePublish = "live_publish"

archiveResponse :: AccountContext -> AccountId -> Request -> T.Text -> Connection -> IO Response
archiveResponse context expected request requestId connection
  | headerValues hContentType request /= ["application/json"] = pure (invalidRequest requestId)
  | otherwise =
      case canonicalOperationHeader request of
        Nothing -> pure (invalidRequest requestId)
        Just operation -> do
          -- A single archive connection slot covers the complete body and
          -- operation, bounding concurrent large body allocations in this lab.
          body <- readBoundedBody (13 * 1024 * 1024) request
          case body of
            Left failure -> pure (bodyFailureResponse requestId failure)
            Right bytes ->
              case decodeArchiveRequest bytes operation of
                Left domainError -> pure (domainErrorResponse requestId domainError)
                Right archiveRequest -> do
                  result <- archiveSession connection context expected archiveRequest
                  pure (either (domainErrorResponse requestId) archiveResultResponse result)

canonicalOperationHeader :: Request -> Maybe T.Text
canonicalOperationHeader request = do
  candidate <- singleTextHeader "Idempotency-Key" request
  operation <- mkOperationId candidate
  if UUID.toText (operationUUID operation) == candidate then Just candidate else Nothing

archiveResultResponse :: ArchiveResult -> Response
archiveResultResponse result =
  jsonResponse (if createdNew result then status201 else status200) (receiptValue (archiveReceipt result))

sessionResponse :: AccountContext -> AccountId -> Request -> T.Text -> B.ByteString -> Connection -> IO Response
sessionResponse context expected request requestId segment connection
  | not (noRequestBody request) = pure (invalidRequest requestId)
  | otherwise =
      case canonicalSession segment of
        Nothing -> pure (invalidRequest requestId)
        Just session -> do
          result <- loadArchivedSession connection context expected session
          pure $ case result of
            Left domainError -> domainErrorResponse requestId domainError
            Right Nothing -> failureResponse requestId status404 "not_found" False
            Right (Just original) -> jsonResponse status200 (sessionValue original)

canonicalSession :: B.ByteString -> Maybe SessionId
canonicalSession bytes = do
  candidate <- either (const Nothing) Just (TE.decodeUtf8' bytes)
  session <- mkSessionId candidate
  if UUID.toText (sessionUUID session) == candidate then Just session else Nothing

-- The approved error contract is explicit. Never expose a SQL/decoder diagnostic.
domainErrorResponse :: T.Text -> DomainError -> Response
domainErrorResponse requestId domainError =
  case domainError of
    EmptyOriginal -> invalidRequest requestId
    OriginalTooLarge -> bodyFailureResponse requestId BodyTooLarge
    InvalidUnicode -> clientFailure status400 "invalid_unicode"
    InvalidTimestamp -> invalidRequest requestId
    InvalidJson -> invalidRequest requestId
    WrongAccount -> clientFailure status403 "forbidden"
    InvalidCredential -> unauthenticated requestId
    AdditionalAuthorizationRequired -> clientFailure status403 "forbidden"
    OperationConflict -> clientFailure status409 "operation_conflict"
    SessionTrashed -> clientFailure status409 "session_trashed"
    SessionPurged -> clientFailure status410 "session_purged"
    AccountUnavailable -> unauthenticated requestId
    CloudNotEntitled -> clientFailure status403 "cloud_not_entitled"
    UnexpectedStorage -> temporaryFailure requestId
  where
    clientFailure status reason = failureResponse requestId status reason False
