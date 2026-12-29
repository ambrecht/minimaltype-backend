{-# LANGUAGE OverloadedStrings #-}

module Modules.Identity.Context
  ( AccountContext,
    authenticate,
    accountId,
    revalidateContext,
    revokeToken,
  )
where

import Core.Types
import qualified Data.ByteString as B
import qualified Data.Text as T
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Modules.Identity.Token (fingerprintPresentedToken)

-- Only this module can construct an authenticated account capability.
-- Do not derive Show: opaque credentials and fingerprints must never appear in logs.
data AccountContext = AccountContext AccountId B.ByteString

accountId :: AccountContext -> AccountId
accountId (AccountContext authenticatedAccount _) = authenticatedAccount

-- Caller supplies dedicated auth-role connection, not manuscript role.
authenticate :: Connection -> T.Text -> IO (Maybe AccountContext)
authenticate authConnection token =
  case fingerprintPresentedToken token of
    Nothing -> pure Nothing
    Just digest -> lookupActiveAccount authConnection digest

lookupActiveAccount :: Connection -> B.ByteString -> IO (Maybe AccountContext)
lookupActiveAccount authConnection digest = do
  matchingAccounts <-
    query
      authConnection
      "SELECT genesis.authenticate_token(?)"
      (Only (Binary digest)) ::
      IO [Only (Maybe UUID)]
  pure $ case matchingAccounts of
    [Only (Just owner)] -> fmap (`AccountContext` digest) (mkAccountId (UUID.toText owner))
    _ -> Nothing

-- Must be called after owner context set and owner lock acquired by caller.
revalidateContext :: Connection -> AccountContext -> IO Bool
revalidateContext connection (AccountContext _ digest) = do
  validity <-
    query
      connection
      "SELECT genesis.context_token_valid(?)"
      (Only (Binary digest)) ::
      IO [Only Bool]
  pure (validity == [Only True])

revokeToken :: Connection -> T.Text -> IO Bool
revokeToken authConnection token =
  case fingerprintPresentedToken token of
    Nothing -> pure False
    Just digest -> do
      revoked <-
        query
          authConnection
          "SELECT genesis.revoke_token(?)"
          (Only (Binary digest)) ::
          IO [Only Bool]
      pure (revoked == [Only True])
