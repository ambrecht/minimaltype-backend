{-# LANGUAGE DataKinds #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeOperators #-}

-- Servant hosts the versioned private lab API. Raw is deliberate: the
-- approved strict JSON and early streamed limits need control before a
-- request decoder allocates a complete body.
module Infrastructure.HTTP.PrivateAPI (privateApplication) where

import Control.Concurrent.MVar (MVar)
import qualified Data.ByteString as B
import Data.Tagged (Tagged (..))
import Database.PostgreSQL.Simple (Connection)
import Infrastructure.HTTP.Archive (archiveApplication)
import Infrastructure.HTTP.Identity (identityApplication)
import Modules.Identity.Login (ChallengeDelivery)
import Modules.Identity.Token (RateLimitSecret)
import Network.Wai (Application, rawPathInfo)
import Servant (Proxy (..), Raw, serve, type (:>))

type PrivateAPI = "api" :> "v1" :> Raw

privateApplication ::
  B.ByteString ->
  MVar Connection ->
  MVar Connection ->
  RateLimitSecret ->
  (ChallengeDelivery -> IO ()) ->
  Application
privateApplication expectedHost authSlot archiveSlot rateSecret deliver =
  serve (Proxy :: Proxy PrivateAPI) (Tagged dispatch)
  where
    identity = identityApplication expectedHost authSlot rateSecret deliver
    archive = archiveApplication expectedHost authSlot archiveSlot
    dispatch request respond
      | "/api/v1/auth/" `B.isPrefixOf` rawPathInfo request = identity request respond
      | otherwise = archive request respond
