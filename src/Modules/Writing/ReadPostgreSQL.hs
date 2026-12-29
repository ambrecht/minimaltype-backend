{-# LANGUAGE OverloadedStrings #-}

module Modules.Writing.ReadPostgreSQL (loadArchivedSession) where

import Core.Error
import Core.Types
import Database.PostgreSQL.Simple
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (ReadOwnArchive))
import Modules.Identity.Context
import Modules.Writing.ReadModel
import Modules.Writing.StoredSession (decodeStoredSession)

loadArchivedSession ::
  Connection ->
  AccountContext ->
  AccountId ->
  SessionId ->
  IO (Either DomainError (Maybe ArchivedSession))
loadArchivedSession connection context expectedAccount session = asResult $
  withAuthorizedAccount connection context expectedAccount ReadOwnArchive SharedRead $ \transactionConnection owner _ -> do
    let resource = sessionUUID session
    purged <-
      query
        transactionConnection
        "SELECT EXISTS (SELECT 1 FROM genesis.purged_sessions WHERE owner_id = ? AND session_id = ?)"
        (owner, resource) ::
        IO [Only Bool]
    case purged of
      [Only True] -> reject SessionPurged
      [Only False] -> pure ()
      _ -> reject UnexpectedStorage
    rows <-
      query
        transactionConnection
        "SELECT original.schema_version, original.original_utf8, \
        \       encode(original.original_sha256, 'hex'), original.utf16_units, \
        \       original.started_at, original.completed_at, original.archived_at, \
        \       state.revision, state.trashed_at, state.title, state.tags, state.status, state.metadata_version \
        \FROM genesis.originals AS original \
        \JOIN genesis.session_state AS state \
        \  ON state.owner_id = original.owner_id AND state.session_id = original.session_id \
        \WHERE original.owner_id = ? AND original.session_id = ?"
        (owner, resource)
    case rows of
      [] -> do
        -- A missing lifecycle row is a storage error, not a fictional 404.
        originalExists <-
          query
            transactionConnection
            "SELECT EXISTS (SELECT 1 FROM genesis.originals WHERE owner_id = ? AND session_id = ?)"
            (owner, resource) ::
            IO [Only Bool]
        if originalExists == [Only False] then pure Nothing else reject UnexpectedStorage
      [row] -> Just <$> decodeStoredSession expectedAccount session row
      _ -> reject UnexpectedStorage
