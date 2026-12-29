{-# LANGUAGE OverloadedStrings #-}

module Modules.Identity.Account (AccountSummary (..), loadAccountSummary) where

import Core.Error
import Core.Types
import Data.Time (UTCTime)
import Database.PostgreSQL.Simple
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (ActiveEntitlement, Capability (ReadOwnAccount), activeEntitlements)
import Modules.Identity.Context

data AccountSummary = AccountSummary
  { summaryAccount :: AccountId,
    summarySessionExpiry :: UTCTime,
    summaryEntitlements :: [ActiveEntitlement]
  }
  deriving (Eq, Show)

loadAccountSummary :: Connection -> AccountContext -> IO (Either DomainError AccountSummary)
loadAccountSummary connection context = asResult $
  withAuthorizedAccount connection context (accountId context) ReadOwnAccount SharedRead $ \transactionConnection owner _ -> do
    entitlements <- activeEntitlements transactionConnection owner >>= either reject pure
    pure (AccountSummary (accountId context) (accountSessionExpiresAt context) entitlements)
