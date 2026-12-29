{-# LANGUAGE OverloadedStrings #-}

module Modules.Sync.PostgreSQL (pullWindow) where

import Control.Monad (unless, when)
import Core.Error
import Core.Types
import Data.Int (Int64)
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (..))
import Modules.Identity.Context
import Modules.Sync.Domain

-- Internal page; wire opaque cursor and epoch/HMAC validation remain a later gate.
pullWindow :: Connection -> AccountContext -> AccountId -> Int64 -> Maybe Int64 -> Int -> IO (Either DomainError Window)
pullWindow c ctx expected after frozenHigh limit
  | accountId ctx /= expected = pure (Left WrongAccount)
  | after < 0 || limit < 1 || limit > 500 = pure (Left InvalidJson)
  | otherwise = asResult $ withTransaction c $ do
      owner <- ownerContext c ctx
      current <- assertAccount c ctx owner SynchronizeDevices SharedRead
      let h = maybe current id frozenHigh
      when (h < after || h > current) (reject InvalidJson)
      rows <- query c "SELECT seq,session_id FROM genesis.changes WHERE owner_id=? AND seq>? AND seq<=? ORDER BY seq LIMIT ?" (owner, after, h, limit) :: IO [(Int64, UUID)]
      cs <- traverse (\(n, sid) -> case mkSessionId (UUID.toText sid) of Just s -> pure (Change n s); Nothing -> reject UnexpectedStorage) rows
      let pos = foldl (\_ x -> sequenceNumber x) after cs; w = Window after h cs (pos < h)
      unless (validateWindow w) (reject UnexpectedStorage)
      pure w
