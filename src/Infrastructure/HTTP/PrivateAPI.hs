{-# LANGUAGE DataKinds #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeOperators #-}

-- Servant hosts the versioned private lab API. Raw is deliberate: the
-- approved strict JSON and early streamed limits need control before a
-- request decoder allocates a complete body.
module Infrastructure.HTTP.PrivateAPI (privateApplication) where

import Control.Concurrent.MVar (newMVar)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as B
import Data.Tagged (Tagged (..))
import Infrastructure.DB.ConnectionSlot (DatabaseSlot, tryUseConnection)
import Infrastructure.HTTP.Archive (archiveApplication)
import Infrastructure.HTTP.Identity (identityApplication)
import Infrastructure.HTTP.Transport
import Modules.Identity.Login (ChallengeDelivery)
import Modules.Identity.Token (RateLimitSecret)
import Modules.Sync.Cursor (CursorSecret)
import Network.HTTP.Types
import Network.Wai (Application, rawPathInfo, rawQueryString, requestMethod)
import Servant (Proxy (..), Raw, serve, type (:<|>) (..), type (:>))

type PrivateAPI = "api" :> "v1" :> Raw :<|> "api" :> "health" :> Raw :<|> "api" :> "ready" :> Raw

privateApplication ::
  B.ByteString ->
  DatabaseSlot ->
  DatabaseSlot ->
  RateLimitSecret ->
  CursorSecret ->
  (ChallengeDelivery -> IO ()) ->
  IO Application
privateApplication expectedHost authSlot archiveSlot rateSecret cursorSecret deliver = do
  identityAdmission <- newAdmission 4
  archiveAdmission <- newAdmission 1
  deliverySlot <- newMVar ()
  let identity =
        withResponseAdmission
          identityAdmission
          (identityApplication expectedHost authSlot rateSecret deliverySlot deliver)
      archive =
        withResponseAdmission
          archiveAdmission
          (archiveApplication expectedHost authSlot archiveSlot cursorSecret)
      dispatch request respond
        | "/api/v1/auth/" `B.isPrefixOf` rawPathInfo request = identity request respond
        | otherwise = archive request respond
  pure
    ( serve
        (Proxy :: Proxy PrivateAPI)
        ( Tagged dispatch
            :<|> Tagged (probeApplication expectedHost (pure True))
            :<|> Tagged (probeApplication expectedHost (databaseReady authSlot archiveSlot))
        )
    )

-- Liveness is process-local; readiness actually leases both bounded role
-- connections, probes them and refuses if unavailable or busy. No secrets or
-- DB diagnostics are returned. This is an isolated operational test route.
probeApplication :: B.ByteString -> IO Bool -> Application
probeApplication expectedHost probe request respond =
  withRequestId
    ( \requestId ->
        if not (isPrivateLoopbackRequest expectedHost request)
          then pure (failureResponse requestId status403 "forbidden" False)
          else
            if requestMethod request /= methodGet
              then pure (methodNotAllowed "GET" requestId)
              else
                if not (noRequestBody request) || not (B.null (rawQueryString request))
                  then pure (invalidRequest requestId)
                  else do
                    healthy <- probe
                    pure
                      ( if healthy
                          then jsonResponse status200 (JSON.object ["status" JSON..= ("ok" :: String)])
                          else temporaryFailure requestId
                      )
    )
    >>= respond . closeRejectedBody request

databaseReady :: DatabaseSlot -> DatabaseSlot -> IO Bool
databaseReady authSlot archiveSlot = do
  auth <- tryUseConnection authSlot (const (pure ()))
  archive <- tryUseConnection archiveSlot (const (pure ()))
  pure (auth == Just () && archive == Just ())
