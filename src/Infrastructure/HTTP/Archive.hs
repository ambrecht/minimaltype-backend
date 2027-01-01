{-# LANGUAGE OverloadedStrings #-}

module Infrastructure.HTTP.Archive (archiveApplication, archiveApplicationWithBoundary, archiveApplicationWithConnections, originalExitApplication, accountExportApplication, productionSearchApplication, privateLiveApplication) where

import Control.Exception (finally, mask, try)
import Core.Error
import Core.Types
import qualified Data.Aeson as JSON
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (parseEither)
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple (Connection)
import Infrastructure.DB.ConnectionSlot (DatabaseSlot)
import Infrastructure.DB.ConnectionUse
import Infrastructure.DB.RolePool (PoolResult (..))
import Infrastructure.HTTP.Json (decodeArchiveRequest, decodeStructuredJson)
import Infrastructure.HTTP.Transport
import Modules.Entitlements.Policy (ActiveEntitlement (..))
import Modules.Identity.Account
import Modules.Identity.Context
import Modules.Live.PostgreSQL
import Modules.Search.PostgreSQL (SearchCandidates (..), queueOwnRebuild, searchOwnCandidates)
import Modules.Sync.AccountExportPostgreSQL (createAccountExport)
import Modules.Sync.Contract.V1 (snapshotPageValue, syncPageValue)
import Modules.Sync.Cursor (CursorSecret)
import Modules.Sync.OriginalExit (defaultOriginalExitLimits, originalExitPageValue)
import Modules.Sync.OriginalExitPostgreSQL (readOriginalExitPage)
import Modules.Sync.PostgreSQL (pullChangesPage)
import Modules.Sync.Snapshot (SnapshotPage, maximumPageBytes)
import Modules.Sync.SnapshotPostgreSQL (exportSnapshotPageWithLimit, recoverSnapshotPageWithLimit)
import Modules.Writing.Contract.V1
import Modules.Writing.Domain (mkOriginal)
import Modules.Writing.PostgreSQL
import Modules.Writing.ReadPostgreSQL
import Network.HTTP.Types
import Network.Wai
import System.Directory (removePathForcibly)
import System.Posix.Temp (mkdtemp)
import Text.Read (readMaybe)

archiveApplication :: B.ByteString -> DatabaseSlot -> DatabaseSlot -> CursorSecret -> Application
archiveApplication expectedHost =
  archiveApplicationWithBoundary (isPrivateLoopbackRequest expectedHost) authenticate (13 * 1024 * 1024) maximumPageBytes

-- A hosted listener applies its explicit service-authenticated boundary and
-- owner-specific credential lookup without forging loopback metadata.
archiveApplicationWithBoundary ::
  (Request -> Bool) ->
  (Connection -> T.Text -> IO (Maybe AccountContext)) ->
  Int ->
  Int64 ->
  DatabaseSlot ->
  DatabaseSlot ->
  CursorSecret ->
  Application
archiveApplicationWithBoundary accepted verify requestLimit snapshotLimit authSlot archiveSlot =
  archiveApplicationWithConnections accepted verify requestLimit snapshotLimit (slotConnectionUse authSlot) (slotConnectionUse archiveSlot)

-- Same reviewed routes/domain/DTO/errors as the historical slot transport;
-- only the internal role-specific lease implementation differs.
archiveApplicationWithConnections ::
  (Request -> Bool) ->
  (Connection -> T.Text -> IO (Maybe AccountContext)) ->
  Int ->
  Int64 ->
  ConnectionUse ->
  ConnectionUse ->
  CursorSecret ->
  Application
archiveApplicationWithConnections accepted verify requestLimit snapshotLimit authAccess archiveAccess cursorSecret request respond =
  withRequestId (routeArchive accepted verify requestLimit snapshotLimit authAccess archiveAccess cursorSecret request)
    >>= respond . closeRejectedBody request

routeArchive ::
  (Request -> Bool) ->
  (Connection -> T.Text -> IO (Maybe AccountContext)) ->
  Int ->
  Int64 ->
  ConnectionUse ->
  ConnectionUse ->
  CursorSecret ->
  Request ->
  T.Text ->
  IO Response
routeArchive accepted verify requestLimit snapshotLimit authAccess archiveAccess cursorSecret request requestId
  | not (accepted request) =
      pure (failureResponse requestId status403 "forbidden" False)
  | requestMethod request == methodGet && rawPathInfo request == "/api/v1/sync/pull" =
      withVerifiedExpectedAccount verify authAccess request requestId $ \context expected ->
        withArchiveLease archiveAccess requestId (syncResponse cursorSecret context expected request requestId)
  | requestMethod request == methodGet && rawPathInfo request == "/api/v1/sync/snapshot" =
      withVerifiedExpectedAccount verify authAccess request requestId $ \context expected ->
        withArchiveLease archiveAccess requestId $
          snapshotResponse recoverSnapshotPageWithLimit snapshotLimit cursorSecret context expected request requestId
  | requestMethod request == methodGet && rawPathInfo request == "/api/v1/export/snapshot" =
      withVerifiedExpectedAccount verify authAccess request requestId $ \context expected ->
        withArchiveLease archiveAccess requestId $
          snapshotResponse exportSnapshotPageWithLimit snapshotLimit cursorSecret context expected request requestId
  | not (B.null (rawQueryString request)) = pure (invalidRequest requestId)
  | otherwise = case (requestMethod request, rawPathInfo request) of
      ("GET", "/api/v1/account") ->
        withVerifiedAccount verify authAccess request requestId $ \context ->
          withArchiveLease archiveAccess requestId (accountResponse context request requestId)
      ("POST", "/api/v1/sessions") ->
        withVerifiedExpectedAccount verify authAccess request requestId $ \context expected ->
          withArchiveLease archiveAccess requestId (archiveResponse requestLimit context expected request requestId)
      ("GET", path)
        | Just segment <- B.stripPrefix "/api/v1/sessions/" path ->
            withVerifiedExpectedAccount verify authAccess request requestId $ \context expected ->
              withArchiveLease archiveAccess requestId (sessionResponse context expected request requestId segment)
      _ -> pure (failureResponse requestId status404 "not_found" False)

-- Authenticate on the narrow auth connection; release before acquiring the
-- archive slot or reading a large body. The domain service revalidates the
-- context under the account lock, including logout while reading the body.
withVerifiedAccount ::
  (Connection -> T.Text -> IO (Maybe AccountContext)) -> ConnectionUse -> Request -> T.Text -> (AccountContext -> IO Response) -> IO Response
withVerifiedAccount verify authAccess request requestId action =
  case bearerToken request of
    Nothing -> pure (unauthenticated requestId)
    Just token -> do
      verification <- tryConnectionUse authAccess (\connection -> verify connection token)
      case verification of
        PoolBusy -> pure (temporaryFailure requestId)
        PoolUnavailable -> pure (temporaryFailure requestId)
        PoolClosed -> pure (temporaryFailure requestId)
        PoolUsed Nothing -> pure (unauthenticated requestId)
        PoolUsed (Just context) -> action context

withVerifiedExpectedAccount ::
  (Connection -> T.Text -> IO (Maybe AccountContext)) ->
  ConnectionUse ->
  Request ->
  T.Text ->
  (AccountContext -> AccountId -> IO Response) ->
  IO Response
withVerifiedExpectedAccount verify authAccess request requestId action =
  withVerifiedAccount verify authAccess request requestId $ \context ->
    case canonicalExpectedAccount request of
      Nothing -> pure (invalidRequest requestId)
      Just expected
        | expected /= accountId context -> pure (failureResponse requestId status403 "forbidden" False)
        | otherwise -> action context expected

withArchiveLease :: ConnectionUse -> T.Text -> (Connection -> IO Response) -> IO Response
withArchiveLease access requestId action = do
  result <- tryConnectionUse access action
  pure $ case result of
    PoolUsed response -> response
    PoolBusy -> temporaryFailure requestId
    PoolUnavailable -> temporaryFailure requestId
    PoolClosed -> temporaryFailure requestId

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

archiveResponse :: Int -> AccountContext -> AccountId -> Request -> T.Text -> Connection -> IO Response
archiveResponse requestLimit context expected request requestId connection
  | headerValues hContentType request /= ["application/json"] = pure (invalidRequest requestId)
  | otherwise =
      case canonicalOperationHeader request of
        Nothing -> pure (invalidRequest requestId)
        Just operation -> do
          -- The admitted archive lease covers the complete body and operation;
          -- the caller bounds concurrent body/response allocations.
          body <- readBoundedBody requestLimit request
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

syncResponse :: CursorSecret -> AccountContext -> AccountId -> Request -> T.Text -> Connection -> IO Response
syncResponse secret context expected request requestId connection
  | not (noRequestBody request) = pure (invalidRequest requestId)
  | otherwise = case syncQuery request of
      Nothing -> pure (invalidRequest requestId)
      Just (cursor, limit) -> do
        result <- pullChangesPage connection context expected secret cursor limit
        pure (either (domainErrorResponse requestId) (jsonResponse status200 . syncPageValue) result)

syncQuery :: Request -> Maybe (Maybe T.Text, Int)
syncQuery request = do
  if B.length (rawQueryString request) <= 8192 then Just () else Nothing
  let parameters = queryString request
  if all (\(name, _) -> name == "cursor" || name == "limit") parameters then Just () else Nothing
  cursor <- optionalParameter "cursor" parameters
  limit <- optionalParameter "limit" parameters
  parsedCursor <- traverse decodeCursorParameter cursor
  parsedLimit <- maybe (Just 100) decodeLimit limit
  pure (parsedCursor, parsedLimit)
  where
    optionalParameter name parameters = case [value | (key, value) <- parameters, key == name] of
      [] -> Just Nothing
      [Just value] -> Just (Just value)
      _ -> Nothing
    decodeCursorParameter input = do
      value <- either (const Nothing) Just (TE.decodeUtf8' input)
      if not (T.null value) && T.length value <= 2048 then Just value else Nothing
    decodeLimit input = do
      value <- either (const Nothing) Just (TE.decodeUtf8' input)
      parsed <- readMaybe (T.unpack value)
      if parsed >= 1 && parsed <= 500 && T.pack (show (parsed :: Int)) == value then Just parsed else Nothing

type SnapshotPageLoader =
  Int64 ->
  Connection ->
  AccountContext ->
  AccountId ->
  CursorSecret ->
  Maybe T.Text ->
  IO (Either DomainError SnapshotPage)

snapshotResponse ::
  SnapshotPageLoader ->
  Int64 ->
  CursorSecret ->
  AccountContext ->
  AccountId ->
  Request ->
  T.Text ->
  Connection ->
  IO Response
snapshotResponse loadPage snapshotLimit secret context expected request requestId connection
  | not (noRequestBody request) = pure (invalidRequest requestId)
  | otherwise = case snapshotQuery request of
      Nothing -> pure (invalidRequest requestId)
      Just page -> do
        result <- loadPage snapshotLimit connection context expected secret page
        pure (either (domainErrorResponse requestId) (jsonResponse status200 . snapshotPageValue) result)

snapshotQuery :: Request -> Maybe (Maybe T.Text)
snapshotQuery request
  | B.length (rawQueryString request) > 8192 = Nothing
  | otherwise = case queryString request of
      [] -> Just Nothing
      [("page", Just input)] -> do
        token <- either (const Nothing) Just (TE.decodeUtf8' input)
        if not (T.null token) && T.length token <= 2048 then Just (Just token) else Nothing
      _ -> Nothing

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
    SnapshotTooLarge -> bodyFailureResponse requestId BodyTooLarge
    CursorExpired -> clientFailure status410 "cursor_expired"
    UnexpectedStorage -> temporaryFailure requestId
  where
    clientFailure status reason = failureResponse requestId status reason False

-- Only the explicitly selected production archive scope calls this new path.
-- Historical Alpha/ordinary route dispatch and mutable s1 are unchanged.
originalExitApplication :: ConnectionUse -> ConnectionUse -> CursorSecret -> Application
originalExitApplication bearerAccess archiveAccess secret request respond =
  withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | rawPathInfo request /= "/api/v2/export/originals" = pure (failureResponse requestId status404 "not_found" False)
      | requestMethod request /= methodGet = pure (methodNotAllowed "GET" requestId)
      | not (noRequestBody request) || any (not . null . (`headerValues` request)) [hContentType, "Idempotency-Key"] = pure (invalidRequest requestId)
      | otherwise = withVerifiedExpectedAccount authenticateProduction bearerAccess request requestId $ \context expected ->
          withArchiveLease archiveAccess requestId $ \connection ->
            case snapshotQuery request of
              Nothing -> pure (invalidRequest requestId)
              Just page -> do
                result <- readOriginalExitPage defaultOriginalExitLimits connection context expected secret page
                pure (either (domainErrorResponse requestId) (jsonResponse status200 . originalExitPageValue) result)

-- Private complete account export. The fresh private directory remains
-- scoped through Warp's response callback (file completely consumed or
-- cancellation), never returned as a URL; every refusal removes it.
accountExportApplication :: ConnectionUse -> ConnectionUse -> Application
accountExportApplication bearerAccess archiveAccess request respond = mask $ \restore -> do
  allocated <- try (mkdtemp "/tmp/mt-account-export.XXXXXX") :: IO (Either IOError FilePath)
  case allocated of
    Left _ -> restore (withRequestId (pure . temporaryFailure) >>= respond . closeRejectedBody request)
    Right directory ->
      restore (withRequestId (route directory) >>= respond . closeRejectedBody request)
        `finally` removePathForcibly directory
  where
    route directory requestId
      | rawPathInfo request /= "/api/v2/export/account" = pure (failureResponse requestId status404 "not_found" False)
      | requestMethod request /= methodGet = pure (methodNotAllowed "GET" requestId)
      | not (noRequestBody request) || not (B.null (rawQueryString request)) || any (not . null . (`headerValues` request)) [hContentType, "Idempotency-Key", "Range", "If-Range", "If-None-Match", "If-Modified-Since", "If-Match", "If-Unmodified-Since"] = pure (invalidRequest requestId)
      | otherwise = withVerifiedExpectedAccount authenticateProduction bearerAccess request requestId $ \context expected ->
          withArchiveLease archiveAccess requestId $ \connection -> do
            result <- createAccountExport directory connection context expected
            pure (either (domainErrorResponse requestId) privateNdjsonResponse result)

-- Only wired in the private production archive dispatcher. The old planned
-- v1 sessions/search contract remains untouched. POST keeps private search
-- terms out of URL/access logs. Response contains candidates, never full text.
data SearchCommand = SearchQuery T.Text Int (Maybe SessionId) | SearchRebuild SessionId

productionSearchApplication :: ConnectionUse -> ConnectionUse -> Application
productionSearchApplication authAccess archiveAccess request respond =
  withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | requestMethod request /= methodPost = pure (methodNotAllowed "POST" requestId)
      | not (B.null (rawQueryString request)) || headerValues hContentType request /= ["application/json"] || not (null (headerValues "Idempotency-Key" request)) = pure (invalidRequest requestId)
      | otherwise = withVerifiedExpectedAccount authenticateProduction authAccess request requestId $ \context expected -> do
          body <- readBoundedBody 8192 request
          case body of
            Left failure -> pure (bodyFailureResponse requestId failure)
            Right bytes -> case decodeStructuredJson bytes >>= either (const (Left InvalidJson)) Right . parseEither parseCommand of
              Left _ -> pure (invalidRequest requestId)
              Right command -> withArchiveLease archiveAccess requestId $ \connection ->
                case command of
                  SearchQuery text limit after -> do
                    result <- searchOwnCandidates connection context expected text limit after
                    pure (either (domainErrorResponse requestId) (jsonResponse status200 . searchValue) result)
                  SearchRebuild session -> do
                    result <- queueOwnRebuild connection context expected session
                    pure (either (domainErrorResponse requestId) (\accepted -> if accepted then emptyResponse status204 else failureResponse requestId status404 "not_found" False) result)
    parseCommand = JSON.withObject "PrivateSearch" $ \fields ->
      if rawPathInfo request == "/api/v2/search/rebuild"
        then do
          if KM.size fields == 1 && KM.member "sessionId" fields then pure () else fail "unexpected fields"
          raw <- fields JSON..: "sessionId"
          maybe (fail "invalid session") (pure . SearchRebuild) (canonicalSession (TE.encodeUtf8 raw))
        else do
          if KM.size fields == 3 && all (`KM.member` fields) ["query", "limit", "afterSessionId"] then pure () else fail "unexpected fields"
          text <- fields JSON..: "query"
          limit <- fields JSON..: "limit"
          afterRaw <- fields JSON..: "afterSessionId"
          after <- traverse (maybe (fail "invalid page") pure . canonicalSession . TE.encodeUtf8) afterRaw
          if T.null (T.strip text) || T.length text > 1000 || B.length (TE.encodeUtf8 text) > 4000 || T.any (== '\0') text || limit < 1 || limit > 100
            then fail "invalid search"
            else pure (SearchQuery text limit after)
    searchValue (SearchCandidates ids next pending failed) =
      JSON.object
        [ "sessionIds" JSON..= map UUID.toText ids,
          "nextAfterSessionId" JSON..= fmap UUID.toText next,
          "pending" JSON..= pending,
          "failed" JSON..= failed
        ]

-- Only enabled by the explicit standalone private-stage test flag. No
-- reader/SSE/public visibility, client-selected owner, or archive replay.
privateLiveApplication :: ConnectionUse -> ConnectionUse -> Application
privateLiveApplication authAccess archiveAccess request respond =
  withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | requestMethod request /= methodPost = pure (methodNotAllowed "POST" requestId)
      | not (B.null (rawQueryString request)) || headerValues hContentType request /= ["application/json"] = pure (invalidRequest requestId)
      | otherwise = withVerifiedExpectedAccount authenticateProduction authAccess request requestId $ \context expected -> do
          body <- readBoundedBody (32 * 1024) request
          case (body, canonicalOperationHeader request) of
            (Left failure, _) -> pure (bodyFailureResponse requestId failure)
            (Right bytes, Just operationHeader) ->
              case decodeStructuredJson bytes >>= either (const (Left InvalidJson)) Right . parseEither (parseCommand operationHeader) of
                Left _ -> pure (invalidRequest requestId)
                Right (operation, command) -> withArchiveLease archiveAccess requestId $ \connection -> do
                  result <- runPrivateLive connection context expected operation command
                  pure (either (domainErrorResponse requestId) receiptResponse result)
            _ -> pure (invalidRequest requestId)
    parseCommand operationHeader = JSON.withObject "PrivateLive" $ \fields -> do
      rawOperation <- fields JSON..: "operationId"
      operation <- maybe (fail "invalid operation") pure (mkOperationId rawOperation)
      if UUID.toText (operationUUID operation) == rawOperation && rawOperation == operationHeader then pure () else fail "operation mismatch"
      broadcast <- fields JSON..: "broadcastId" >>= canonicalId
      command <- case rawPathInfo request of
        "/api/v2/live/private-test/start" -> do
          exactKeys fields ["operationId", "broadcastId", "visibility", "confirmed"]
          visibility <- fields JSON..: "visibility"
          confirmed <- fields JSON..: "confirmed"
          if visibility == ("private-test" :: T.Text) && confirmed then pure (StartPrivate broadcast) else fail "explicit private consent required"
        "/api/v2/live/private-test/append" -> do
          exactKeys fields ["operationId", "broadcastId", "eventId", "text", "confirmed"]
          confirmed <- fields JSON..: "confirmed"
          if confirmed then pure () else fail "explicit segment confirmation required"
          event <- fields JSON..: "eventId" >>= canonicalId
          text <- fields JSON..: "text"
          if T.length text <= 5000 && B.length (TE.encodeUtf8 text) <= 20000 then pure () else fail "segment limit"
          segment <- either (const (fail "invalid segment")) pure (mkOriginal text)
          pure (AppendPrivate broadcast event segment)
        "/api/v2/live/private-test/stop" -> do
          exactKeys fields ["operationId", "broadcastId"]
          pure (StopPrivate broadcast)
        _ -> fail "unknown route"
      pure (operation, command)
    exactKeys fields keys
      | KM.size fields == length keys && all (`KM.member` fields) keys = pure ()
      | otherwise = fail "unexpected fields"
    canonicalId raw = case UUID.fromText raw of
      Just value | UUID.toText value == raw -> pure value
      _ -> fail "invalid identifier"
    receiptResponse (LiveResult created (LiveReceipt broadcast event sequenceNo state digest)) =
      jsonResponse (if created then status201 else status200) $
        JSON.object
          [ "broadcastId" JSON..= UUID.toText broadcast,
            "eventId" JSON..= fmap UUID.toText event,
            "sequence" JSON..= show sequenceNo,
            "state" JSON..= state,
            "visibility" JSON..= ("private-test" :: T.Text),
            "textSha256" JSON..= digest
          ]
