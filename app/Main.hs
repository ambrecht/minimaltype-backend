{-# LANGUAGE DataKinds #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeOperators #-}

module Main (main) where

import Data.Aeson (Value, object, (.=))
import Network.Wai.Handler.Warp (defaultSettings, runSettings, setHost, setPort)
import Servant (Get, JSON, Proxy (..), Server, serve, (:>))

-- Explicit localhost health only. Archive routes require independently verified
-- real authentication, strict JSON and DB authorization before exposing them.
type Health = "api" :> "health" :> Get '[JSON] Value

health :: Server Health
health =
  pure $
    object
      [ "status" .= ("ok" :: String),
        "mode" .= ("foundation-local-only" :: String)
      ]

main :: IO ()
main =
  runSettings
    (setHost "127.0.0.1" (setPort 8787 defaultSettings))
    (serve (Proxy :: Proxy Health) health)
