{-# LANGUAGE OverloadedStrings #-}

module Modules.Sync.PostgreSQL (pullWindow) where

import Control.Monad (unless, when)
import Core.Error
import Core.Types
import Data.Int (Int64)
import qualified Data.List as List
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (..))
import Modules.Identity.Context
import Modules.Sync.Domain

-- Internal bounded page. A wire cursor and epoch/HMAC still require implementation.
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
  | after < 0 || pageLimit < 1 || pageLimit > 500 = pure (Left InvalidJson)
  | otherwise = asResult $ withTransaction connection $ do
      owner <- ownerContext connection accountContext
      currentSequence <- assertAccount connection accountContext owner SynchronizeDevices SharedRead
      let windowHighWater = maybe currentSequence id frozenHighWater
      when (windowHighWater < after || windowHighWater > currentSequence) (reject InvalidJson)
      pageChanges <- loadWindowChanges connection owner after windowHighWater pageLimit
      let lastSequence = List.foldl' (\_ change -> sequenceNumber change) after pageChanges
          window = Window after windowHighWater pageChanges (lastSequence < windowHighWater)
      unless (validateWindow window) (reject UnexpectedStorage)
      pure window

loadWindowChanges :: Connection -> UUID -> Int64 -> Int64 -> Int -> IO [Change]
loadWindowChanges connection owner after windowHighWater pageLimit = do
  rows <-
    query
      connection
      "SELECT seq, session_id \
      \FROM genesis.changes \
      \WHERE owner_id = ? \
      \  AND seq > ? \
      \  AND seq <= ? \
      \ORDER BY seq \
      \LIMIT ?"
      (owner, after, windowHighWater, pageLimit) ::
      IO [(Int64, UUID)]
  traverse decodeChange rows
  where
    decodeChange (sequenceNumberFromRow, sessionIdentifier) =
      case mkSessionId (UUID.toText sessionIdentifier) of
        Just session -> pure (Change sequenceNumberFromRow session)
        Nothing -> reject UnexpectedStorage
