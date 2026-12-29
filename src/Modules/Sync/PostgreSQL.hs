{-# LANGUAGE OverloadedStrings #-}

module Modules.Sync.PostgreSQL (pullWindow, pullChangesPage, loadEpochAndClock) where

import Control.Monad (unless, when)
import Core.Error
import Core.Types
import Data.Int (Int64)
import qualified Data.List as List
import Data.Text (Text)
import Data.UUID (UUID)
import Database.PostgreSQL.Simple
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (..))
import Modules.Identity.Context
import Modules.Sync.Cursor
import Modules.Sync.Domain

-- Internal bounded page retained for transaction-level regression tests.
pullWindow ::
  Connection ->
  AccountContext ->
  AccountId ->
  Int64 ->
  Maybe Int64 ->
  Int ->
  IO (Either DomainError Window)
pullWindow connection accountContext expectedAccount after frozenHighWater pageLimit
  | accountId accountContext /= expectedAccount = pure (Left WrongAccount)
  | after < 0 || not (validLimit pageLimit) = pure (Left InvalidJson)
  | otherwise = asResult $
      withAuthorizedAccount connection accountContext expectedAccount SynchronizeDevices SharedRead $ \transactionConnection owner currentSequence -> do
        let windowHighWater = maybe currentSequence id frozenHighWater
        when (windowHighWater < after || windowHighWater > currentSequence) (reject InvalidJson)
        loadValidatedWindow transactionConnection owner after windowHighWater pageLimit

pullChangesPage ::
  Connection ->
  AccountContext ->
  AccountId ->
  CursorSecret ->
  Maybe Text ->
  Int ->
  IO (Either DomainError SyncPage)
pullChangesPage connection context expected secret presented pageLimit
  | not (validLimit pageLimit) = pure (Left InvalidJson)
  | otherwise = asResult $
      withAuthorizedAccount connection context expected SynchronizeDevices SharedRead $ \transactionConnection owner currentSequence -> do
        (epoch, now) <- loadEpochAndClock transactionConnection owner
        (after, frozen, expiration) <- establishWindow secret expected epoch now currentSequence presented
        window <- loadValidatedWindow transactionConnection owner after frozen pageLimit
        next <- either reject pure (nextCursor secret expected epoch expiration window)
        pure (SyncPage expected epoch window next)

validLimit :: Int -> Bool
validLimit limit = limit >= 1 && limit <= 500

loadEpochAndClock :: Connection -> UUID -> IO (UUID, Int64)
loadEpochAndClock connection owner = do
  rows <-
    query
      connection
      "SELECT sync_epoch, floor(extract(epoch FROM clock_timestamp()))::bigint \
      \FROM genesis.accounts WHERE owner_id = ?"
      (Only owner)
  case rows of
    [value] -> pure value
    _ -> reject UnexpectedStorage

-- Reuse an active window's high-water and expiry. A completed cursor
-- establishes a new window; the live account counter is never client-owned.
establishWindow ::
  CursorSecret ->
  AccountId ->
  UUID ->
  Int64 ->
  Int64 ->
  Maybe Text ->
  IO (Int64, Int64, Int64)
establishWindow secret expected epoch now currentSequence presented = do
  when (now <= 0 || now > maxBound - cursorLifetime || currentSequence < 0) (reject UnexpectedStorage)
  case presented of
    Nothing -> pure (0, currentSequence, now + cursorLifetime)
    Just token -> do
      claims <- either reject pure (decodeCursor secret now token)
      unless (cursorAccount claims == expected && cursorEpoch claims == epoch) (reject CursorExpired)
      let after = cursorAfter claims
          frozen = maybe currentSequence id (cursorHighWater claims)
          expiration = maybe (now + cursorLifetime) (const (cursorExpires claims)) (cursorHighWater claims)
      when (after > frozen || frozen > currentSequence) (reject CursorExpired)
      pure (after, frozen, expiration)
  where
    cursorLifetime = 30 * 24 * 60 * 60

nextCursor :: CursorSecret -> AccountId -> UUID -> Int64 -> Window -> Either DomainError Text
nextCursor secret owner epoch expiration window = do
  after <- maybe (Left UnexpectedStorage) Right (nextPosition window)
  let frozen = if hasMore window then Just (highWater window) else Nothing
  claims <- maybe (Left UnexpectedStorage) Right (mkCursorClaims owner epoch after frozen expiration)
  pure (encodeCursor secret claims)

loadValidatedWindow :: Connection -> UUID -> Int64 -> Int64 -> Int -> IO Window
loadValidatedWindow connection owner after frozen pageLimit = do
  pageChanges <- loadWindowChanges connection owner after frozen pageLimit
  let lastSequence = List.foldl' (\_ change -> sequenceNumber change) after pageChanges
      window = Window after frozen pageChanges (lastSequence < frozen)
  unless (validateWindow window) (reject UnexpectedStorage)
  pure window

loadWindowChanges :: Connection -> UUID -> Int64 -> Int64 -> Int -> IO [Change]
loadWindowChanges connection owner after windowHighWater pageLimit = do
  rows <-
    query
      connection
      "SELECT seq, session_id, kind, revision_id, resource_revision \
      \FROM genesis.changes \
      \WHERE owner_id = ? \
      \  AND seq > ? \
      \  AND seq <= ? \
      \ORDER BY seq \
      \LIMIT ?"
      (owner, after, windowHighWater, pageLimit) ::
      IO [(Int64, UUID, Text, Maybe UUID, Int64)]
  traverse decodeChange rows
  where
    decodeChange (sequenceId, sessionId, kind, revisionId, revision) =
      either reject pure (decodeStoredChange sequenceId sessionId kind revisionId revision)
