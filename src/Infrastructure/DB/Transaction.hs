{-# LANGUAGE OverloadedStrings #-}

module Infrastructure.DB.Transaction (LockMode (..), ownerContext, assertAccount, reject, asResult) where

import Control.Exception (Exception, throwIO, try)
import Control.Monad (unless)
import Core.Error
import Core.Types
import Data.Int (Int64)
import qualified Data.Text as T
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Modules.Entitlements.Policy
import Modules.Identity.Context

data LockMode = SharedRead | ExclusiveWrite

data Rejected = Rejected DomainError deriving (Show)

instance Exception Rejected

reject :: DomainError -> IO a
reject = throwIO . Rejected

asResult :: IO a -> IO (Either DomainError a)
asResult act = do r <- try act; pure $ case r of Left (Rejected e) -> Left e; Right a -> Right a

ownerContext :: Connection -> AccountContext -> IO UUID
ownerContext c ctx = do
  let owner = accountUUID (accountId ctx)
  _ <- query c "SELECT set_config('app.owner_id', ?, true)" (Only (UUID.toText owner)) :: IO [Only T.Text]
  pure owner

assertAccount :: Connection -> AccountContext -> UUID -> Capability -> LockMode -> IO Int64
assertAccount c ctx owner capability lockMode = do
  -- A shared row lock does not serialize concurrent read/pull requests.
  -- Revocation/deletion owner lock and all writers conflict with shared lock.
  rows <- query c (case lockMode of ExclusiveWrite -> "SELECT sync_seq,state FROM genesis.accounts WHERE owner_id=? FOR UPDATE"; SharedRead -> "SELECT sync_seq,state FROM genesis.accounts WHERE owner_id=? FOR SHARE") (Only owner) :: IO [(Int64, T.Text)]
  n <- case rows of [(seqNo, "active")] -> pure seqNo; _ -> reject AccountUnavailable
  valid <- revalidateContext c ctx
  unless valid (reject InvalidCredential)
  requireCapability c owner capability >>= either reject pure
  pure n
