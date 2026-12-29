{-# LANGUAGE OverloadedStrings #-}

module Modules.Entitlements.Policy (Capability (..), requireCapability) where

import Core.Error
import qualified Data.Text as T
import Data.UUID (UUID)
import Database.PostgreSQL.Simple

data Capability
  = ReadOwnArchive
  | ExportOwnArchive
  | ArchiveSession
  | SynchronizeDevices
  | PublishLive
  | DeleteOwnAccount
  deriving (Eq, Show)

-- Identity is checked separately. Retained originals stay readable/exportable
-- even when upload entitlement expires.
requireCapability :: Connection -> UUID -> Capability -> IO (Either DomainError ())
requireCapability connection owner capability =
  case capability of
    ReadOwnArchive -> pure (Right ())
    ExportOwnArchive -> pure (Right ())
    DeleteOwnAccount -> pure (Left AdditionalAuthorizationRequired)
    ArchiveSession -> requireActiveEntitlement connection owner "cloud_sync"
    SynchronizeDevices -> requireActiveEntitlement connection owner "cloud_sync"
    PublishLive -> requireActiveEntitlement connection owner "live_publish"

requireActiveEntitlement :: Connection -> UUID -> T.Text -> IO (Either DomainError ())
requireActiveEntitlement connection owner entitlement = do
  active <-
    query
      connection
      "SELECT EXISTS ( \
      \  SELECT 1 \
      \  FROM genesis.entitlements \
      \  WHERE owner_id = ? \
      \    AND entitlement = ? \
      \    AND valid_until > clock_timestamp() \
      \)"
      (owner, entitlement) ::
      IO [Only Bool]
  pure $ if active == [Only True] then Right () else Left CloudNotEntitled
