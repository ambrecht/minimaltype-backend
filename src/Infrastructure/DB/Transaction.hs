{-# LANGUAGE OverloadedStrings #-}

module Infrastructure.DB.Transaction
  ( LockMode (..),
    withAuthorizedAccount,
    reject,
    asResult,
  )
where

import Control.Exception (Exception, throwIO, try)
import Control.Monad (unless)
import Core.Error
import Core.Types
import Data.Int (Int64)
import qualified Data.Text as T
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import qualified Database.PostgreSQL.Simple.Transaction as Transaction
import Modules.Entitlements.Policy
import Modules.Identity.Context

data LockMode = SharedRead | ExclusiveWrite

data Rejected = Rejected DomainError deriving (Show)

instance Exception Rejected

reject :: DomainError -> IO a
reject = throwIO . Rejected

-- Only explicit domain rejections become values. Unexpected storage errors
-- and asynchronous cancellation are not silently converted to success.
asResult :: IO a -> IO (Either DomainError a)
asResult operation = do
  result <- try operation
  pure $ case result of
    Left (Rejected domainError) -> Left domainError
    Right value -> Right value

-- This is the only supported entry to an owner-scoped operation. It
-- acquires and validates on the very connection supplied to the callback.
-- The callback cannot begin until all authorization steps have succeeded.
withAuthorizedAccount ::
  Connection ->
  AccountContext ->
  AccountId ->
  Capability ->
  LockMode ->
  (Connection -> UUID -> Int64 -> IO a) ->
  IO a
withAuthorizedAccount connection context expectedAccount capability lockMode operation
  | accountId context /= expectedAccount = reject WrongAccount
  | otherwise = Transaction.withTransactionMode (Transaction.TransactionMode Transaction.ReadCommitted Transaction.ReadWrite) connection $ do
      owner <- ownerContext connection context
      sequenceNumber <- assertAccount connection context owner capability lockMode
      operation connection owner sequenceNumber

ownerContext :: Connection -> AccountContext -> IO UUID
ownerContext connection accountContext = do
  let owner = accountUUID (accountId accountContext)
  _ <-
    query
      connection
      "SELECT set_config('app.owner_id', ?, true)"
      (Only (UUID.toText owner)) ::
      IO [Only T.Text]
  pure owner

-- Caller must already be inside the transaction and have set owner context
-- on this same connection. Shared readers coexist; all writers and revocation
-- use the owner lock order.
assertAccount :: Connection -> AccountContext -> UUID -> Capability -> LockMode -> IO Int64
assertAccount connection accountContext owner capability lockMode = do
  currentSequence <- lockActiveAccount connection owner lockMode
  credentialValid <- revalidateContext connection accountContext
  unless credentialValid (reject InvalidCredential)
  requireCapability connection owner capability >>= either reject pure
  pure currentSequence

lockActiveAccount :: Connection -> UUID -> LockMode -> IO Int64
lockActiveAccount connection owner lockMode = do
  let statement =
        case lockMode of
          ExclusiveWrite ->
            "SELECT sync_seq, state \
            \FROM genesis.accounts \
            \WHERE owner_id = ? \
            \FOR UPDATE"
          SharedRead ->
            "SELECT sync_seq, state \
            \FROM genesis.accounts \
            \WHERE owner_id = ? \
            \FOR SHARE"
  accounts <- query connection statement (Only owner) :: IO [(Int64, T.Text)]
  case accounts of
    [(currentSequence, "active")] -> pure currentSequence
    _ -> reject AccountUnavailable
