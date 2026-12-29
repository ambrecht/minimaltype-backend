{-# LANGUAGE OverloadedStrings #-}

-- Separately composed service boundary. The reverse proxy terminates TLS
-- and only forwards the configured authority. Every path requires the BFF
-- key, while manuscript paths independently require a verified owner token.
module Infrastructure.HTTP.HostedAPI (HostedServiceKey, mkHostedServiceKey, hostedApplication) where

import qualified Data.Aeson as JSON
import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.Text as T
import Database.PostgreSQL.Simple (Connection, Only (..), query_)
import Infrastructure.DB.ConnectionSlot (DatabaseSlot, tryUseConnection)
import Infrastructure.HTTP.Archive (archiveApplicationWithBoundary)
import Infrastructure.HTTP.HostedIdentity (hostedIdentityApplication)
import Infrastructure.HTTP.Identity (hostedLogoutApplication)
import Infrastructure.HTTP.Transport
import Modules.Identity.Context (authenticateHosted)
import Modules.Sync.Cursor (CursorSecret)
import Network.HTTP.Types
import Network.Wai

newtype HostedServiceKey = HostedServiceKey B.ByteString

mkHostedServiceKey :: B.ByteString -> Maybe HostedServiceKey
mkHostedServiceKey bytes
  | B.length bytes == 64 && BC.all isHex bytes = Just (HostedServiceKey bytes)
  | otherwise = Nothing
  where
    isHex character = (character >= '0' && character <= '9') || (character >= 'a' && character <= 'f')

hostedApplication :: HostedServiceKey -> DatabaseSlot -> DatabaseSlot -> CursorSecret -> IO Application
hostedApplication serviceKey authSlot archiveSlot cursorSecret = do
  identityAdmission <- newAdmission 2
  archiveAdmission <- newAdmission 1
  let accepted = serviceRequest serviceKey
      identity = withResponseAdmission identityAdmission (hostedIdentityApplication accepted authSlot)
      logout = withResponseAdmission identityAdmission (hostedLogoutApplication accepted authSlot)
      archive =
        withResponseAdmission archiveAdmission $
          archiveApplicationWithBoundary accepted authenticateHosted 3700000 3800000 authSlot archiveSlot cursorSecret
      dispatch request respond
        | not (accepted request) = rejectRequest status403 "forbidden" request respond
        | rawPathInfo request == "/api/health" = probe (pure True) request respond
        | rawPathInfo request == "/api/ready" = probe databaseReady request respond
        | "/api/v1/alpha/" `B.isPrefixOf` rawPathInfo request = identity request respond
        | rawPathInfo request == "/api/v1/auth/logout" = logout request respond
        | "/api/v1/auth/" `B.isPrefixOf` rawPathInfo request = rejectRequest status404 "not_found" request respond
        | "/api/v1/" `B.isPrefixOf` rawPathInfo request = archive request respond
        | otherwise = rejectRequest status404 "not_found" request respond
      databaseReady = do
        -- A fresh connection verifies database/role/owner configuration at
        -- open; an existing slot is re-probed and owner liveness rechecked.
        auth <- tryUseConnection authSlot ownerExists
        archiveDB <- tryUseConnection archiveSlot ownerExists
        pure (auth == Just True && archiveDB == Just True)
  pure dispatch

serviceRequest :: HostedServiceKey -> Request -> Bool
serviceRequest (HostedServiceKey expected) request =
  headerValues "Host" request == ["api-alpha.ambrecht.de"]
    && all (\header -> null (headerValues header request)) forbiddenHeaders
    && case headerValues "X-MinimalType-Alpha-Key" request of
      [presented] -> B.length presented == B.length expected && BA.constEq expected presented
      _ -> False
  where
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

rejectRequest :: Status -> T.Text -> Application
rejectRequest status reason request respond =
  withRequestId (\requestId -> pure (failureResponse requestId status reason False))
    >>= respond . closeRejectedBody request

probe :: IO Bool -> Application
probe readiness request respond =
  withRequestId route >>= respond . closeRejectedBody request
  where
    route requestId
      | requestMethod request /= methodGet = pure (methodNotAllowed "GET" requestId)
      | not (noRequestBody request) || not (B.null (rawQueryString request)) = pure (invalidRequest requestId)
      | otherwise = do
          healthy <- readiness
          pure $
            if healthy
              then jsonResponse status200 (JSON.object ["status" JSON..= ("ok" :: String)])
              else temporaryFailure requestId

ownerExists :: Connection -> IO Bool
ownerExists connection = do
  rows <- query_ connection "SELECT genesis.alpha_owner_id() IS NOT NULL" :: IO [Only Bool]
  pure (rows == [Only True])
