{-# LANGUAGE OverloadedStrings #-}

-- Disabled internal archive/readiness composition. No entry, lifecycle,
-- public HTTP, deployable runtime or Alpha route wiring.
module Infrastructure.HTTP.ProductionArchiveTransport
  ( ArchiveLimits,
    mkArchiveLimits,
    productionArchiveApplication,
    productionArchiveApplicationObserved,
    productionArchiveApplicationObservedWithPrivateLive,
    productionArchiveApplicationComparison,
  )
where

import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Text as T
import Infrastructure.DB.ConnectionUse
import Infrastructure.DB.RoleComposition
import Infrastructure.DB.RolePool (PoolResult (..), PoolWaitPolicy)
import Infrastructure.HTTP.Archive (accountExportApplication, archiveApplicationWithConnections, originalExitApplication, privateLiveApplication, productionSearchApplication)
import Infrastructure.HTTP.ProductionArchiveKey
import Infrastructure.HTTP.Transport
import Modules.Identity.Context (accountId, authenticateProduction, revokeProductionContext)
import Modules.Sync.Cursor (CursorSecret)
import Network.HTTP.Types
import Network.Wai

data ArchiveLimits = ArchiveLimits Int Int64

-- Upper bounds retain the existing reviewed hosted contract. Smaller
-- isolated snapshot cap exercises real continuation; not production tuning.
mkArchiveLimits :: Int -> Int64 -> Maybe ArchiveLimits
mkArchiveLimits bodyBytes snapshotBytes
  | bodyBytes >= 1 && bodyBytes <= 3700000 && snapshotBytes > 8192 && snapshotBytes <= 3800000 = Just (ArchiveLimits bodyBytes snapshotBytes)
  | otherwise = Nothing

productionArchiveApplication :: ArchiveServiceKey -> ArchiveLimits -> RolePools -> ReadinessMonitor -> CursorSecret -> IO Application
productionArchiveApplication key limits pools monitor cursorSecret = do
  admission <- newAdmission 2
  exportAdmission <- newAdmission 1
  pure (archiveWithAdmission False admission exportAdmission key limits (laneConnectionUse pools BearerLane) (laneConnectionUse pools ArchiveLane) monitor cursorSecret)

-- Same fixed composition/permit boundary, aggregate-only in-process observer
-- for the isolated workload harness. No metrics endpoint or runtime config.
productionArchiveApplicationObserved :: ArchiveServiceKey -> ArchiveLimits -> RolePools -> ReadinessMonitor -> CursorSecret -> IO (Application, IO AdmissionStats)
productionArchiveApplicationObserved = productionArchiveApplicationObservedWithPrivateLive False

-- Deliberate private-test runtime selection only, not public BFF.
productionArchiveApplicationObservedWithPrivateLive :: Bool -> ArchiveServiceKey -> ArchiveLimits -> RolePools -> ReadinessMonitor -> CursorSecret -> IO (Application, IO AdmissionStats)
productionArchiveApplicationObservedWithPrivateLive enabled key limits pools monitor cursorSecret = do
  (admission, snapshot) <- newObservedAdmission 2
  exportAdmission <- newAdmission 1
  pure (archiveWithAdmission enabled admission exportAdmission key limits (laneConnectionUse pools BearerLane) (laneConnectionUse pools ArchiveLane) monitor cursorSecret, snapshot)

-- Explicit isolated A/B comparison. Both variants retain admission2 and
-- the same RolePools; only BearerLane may wait. No public metrics endpoint,
-- configuration switch, runtime activation or new route.
productionArchiveApplicationComparison :: Maybe PoolWaitPolicy -> ArchiveServiceKey -> ArchiveLimits -> RolePools -> ReadinessMonitor -> CursorSecret -> IO (Application, IO AdmissionStats, IO LeaseStats, IO LeaseStats)
productionArchiveApplicationComparison policy key limits pools monitor cursorSecret = do
  (admission, admissionSnapshot) <- newObservedAdmission 2
  exportAdmission <- newAdmission 1
  (bearer, bearerSnapshot) <- observeConnectionUse $ maybe (laneConnectionUse pools BearerLane) (waitingBearerConnectionUse pools) policy
  (archive, archiveSnapshot) <- observeConnectionUse (laneConnectionUse pools ArchiveLane)
  pure (archiveWithAdmission False admission exportAdmission key limits bearer archive monitor cursorSecret, admissionSnapshot, bearerSnapshot, archiveSnapshot)

archiveWithAdmission :: Bool -> Admission -> Admission -> ArchiveServiceKey -> ArchiveLimits -> ConnectionUse -> ConnectionUse -> ReadinessMonitor -> CursorSecret -> Application
archiveWithAdmission liveEnabled admission exportAdmission key (ArchiveLimits bodyLimit snapshotLimit) bearerAccess archiveAccess monitor cursorSecret =
  let accepted = authorizedArchive key
      archive =
        withResponseAdmission admission $
          archiveApplicationWithConnections accepted authenticateProduction bodyLimit snapshotLimit bearerAccess archiveAccess cursorSecret
      logout = withResponseAdmission admission (productionLogout bearerAccess)
      originalExit = withResponseAdmission admission (originalExitApplication bearerAccess archiveAccess cursorSecret)
      live = withResponseAdmission admission (privateLiveApplication bearerAccess archiveAccess)
      search = withResponseAdmission admission (productionSearchApplication bearerAccess archiveAccess)
      completeExport = withResponseAdmission admission (withResponseAdmission exportAdmission (accountExportApplication bearerAccess archiveAccess))
      dispatch request respond
        | not (accepted request) = reply request respond (\requestId -> failureResponse requestId status403 "forbidden" False)
        | not (unambiguousFraming request) || not (singleSensitiveHeaders request) = reply request respond invalidRequest
        | rawPathInfo request == "/internal/v1/prod-archive/ready" = readiness monitor request respond
        | rawPathInfo request == "/api/v1/auth/logout" = logout request respond
        | rawPathInfo request == "/api/v2/export/originals" = originalExit request respond
        | rawPathInfo request == "/api/v2/export/account" = completeExport request respond
        | rawPathInfo request `elem` ["/api/v2/search", "/api/v2/search/rebuild"] = search request respond
        | liveEnabled && rawPathInfo request `elem` ["/api/v2/live/private-test/start", "/api/v2/live/private-test/append", "/api/v2/live/private-test/stop"] = live request respond
        | not (archivePath (rawPathInfo request)) = reply request respond (\requestId -> failureResponse requestId status404 "not_found" False)
        -- Account-summary authority derives solely from the bearer, never
        -- an ignored caller-supplied expected-owner selector.
        | rawPathInfo request == "/api/v1/account" && not (null (headerValues "X-Expected-Account" request)) = reply request respond invalidRequest
        | otherwise = archive request respond
   in dispatch

archivePath :: B.ByteString -> Bool
archivePath path =
  path `elem` ["/api/v1/account", "/api/v1/sessions", "/api/v1/sync/pull", "/api/v1/sync/snapshot", "/api/v1/export/snapshot"]
    || "/api/v1/sessions/" `B.isPrefixOf` path

unambiguousFraming :: Request -> Bool
unambiguousFraming request = case (headerValues hContentLength request, headerValues "Transfer-Encoding" request) of
  ([_], []) -> True
  ([], ["chunked"]) -> True
  ([], []) -> True
  _ -> False

singleSensitiveHeaders :: Request -> Bool
singleSensitiveHeaders request = all ((<= 1) . length . (`headerValues` request)) [hAuthorization, "X-Expected-Account", "Idempotency-Key", hContentType]

reply :: Request -> (Response -> IO ResponseReceived) -> (T.Text -> Response) -> IO ResponseReceived
reply request respond route = withRequestId (pure . route) >>= respond . closeRejectedBody request

-- Key-only, empty GET. Snapshot observation is read-only and bypasses work
-- admission; no connection, health callback, user bearer or role detail.
readiness :: ReadinessMonitor -> Application
readiness monitor request respond = withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | requestMethod request /= methodGet = pure (methodNotAllowed "GET" requestId)
      | not (noRequestBody request) || not (B.null (rawQueryString request)) || any (not . null . (`headerValues` request)) [hAuthorization, "X-Expected-Account", "Idempotency-Key", hContentType] = pure (invalidRequest requestId)
      | otherwise = do
          snapshot <- readinessSnapshot monitor
          pure $ case readinessStatus snapshot of
            Ready -> jsonResponse status200 (JSON.object ["status" JSON..= ("ok" :: String)])
            NotReadyUnavailable -> temporaryFailure requestId
            NotReadyUnknown -> temporaryFailure requestId

-- Only an exact scoped production bearer can revoke itself. The bearer
-- connection has no manuscript, entry-issuance or Alpha authority.
productionLogout :: ConnectionUse -> Application
productionLogout access request respond = withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | requestMethod request /= methodPost = pure (methodNotAllowed "POST" requestId)
      | not (noRequestBody request) || not (B.null (rawQueryString request)) || any (not . null . (`headerValues` request)) ["Idempotency-Key", hContentType] = pure (invalidRequest requestId)
      | otherwise = case (bearerToken request, canonicalExpectedAccount request) of
          (Nothing, _) -> pure (unauthenticated requestId)
          (_, Nothing) -> pure (invalidRequest requestId)
          (Just token, Just expected) -> do
            result <- tryConnectionUse access $ \connection -> do
              context <- authenticateProduction connection token
              case context of
                Nothing -> pure (unauthenticated requestId)
                Just verified
                  | accountId verified /= expected -> pure (failureResponse requestId status403 "forbidden" False)
                  | otherwise -> do
                      revoked <- revokeProductionContext connection verified
                      pure (if revoked then emptyResponse status204 else unauthenticated requestId)
            pure $ case result of
              PoolUsed response -> response
              _ -> temporaryFailure requestId
