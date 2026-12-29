{-# LANGUAGE OverloadedStrings #-}

module Modules.Entitlements.Policy (Capability (..), requireCapability) where

import Core.Error
import qualified Data.Text as T
import Data.UUID (UUID)
import Database.PostgreSQL.Simple

data Capability = ReadOwnArchive | ExportOwnArchive | ArchiveSession | SynchronizeDevices | PublishLive | DeleteOwnAccount deriving (Eq, Show)

-- Account state and actual credential validation are separate from product
-- entitlements. Reads/exports of own retained data are not upload privileges.
-- No retention/purge automation is enabled; grace policy is a release decision.
requireCapability :: Connection -> UUID -> Capability -> IO (Either DomainError ())
requireCapability c owner capability = case capability of
  ReadOwnArchive -> pure (Right ())
  ExportOwnArchive -> pure (Right ())
  DeleteOwnAccount -> pure (Left AdditionalAuthorizationRequired) -- no destructive permission until dedicated reauthentication gate
  ArchiveSession -> entitled "cloud_sync"
  SynchronizeDevices -> entitled "cloud_sync"
  PublishLive -> entitled "live_publish"
  where
    entitled name = do
      rows <- query c "SELECT EXISTS(SELECT 1 FROM genesis.entitlements WHERE owner_id=? AND entitlement=? AND valid_until>clock_timestamp())" (owner, name :: T.Text) :: IO [Only Bool]
      pure (if rows == [Only True] then Right () else Left CloudNotEntitled)
