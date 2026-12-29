{-# LANGUAGE OverloadedStrings #-}

module Modules.Identity.Context
  ( AccountContext,
    authenticate,
    authenticateHosted,
    accountId,
    accountSessionExpiresAt,
    revalidateContext,
    revokeToken,
    revokeHostedToken,
  )
where

import Core.Types
import qualified Data.ByteString as B
import qualified Data.Text as T
import Data.Time (UTCTime)
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Modules.Identity.Token (fingerprintPresentedToken)

-- Only this module can construct an authenticated account capability.
-- Do not derive Show: opaque credentials and fingerprints must never appear in logs.
data AccountContext = AccountContext AccountId B.ByteString UTCTime

accountId :: AccountContext -> AccountId
accountId (AccountContext authenticatedAccount _ _) = authenticatedAccount

accountSessionExpiresAt :: AccountContext -> UTCTime
accountSessionExpiresAt (AccountContext _ _ expiry) = expiry

-- Caller supplies dedicated auth-role connection, not manuscript role.
authenticate :: Connection -> T.Text -> IO (Maybe AccountContext)
authenticate = authenticateUsing "SELECT account_id, session_expires_at FROM genesis.authenticate_session(?)"

-- Hosted runtime checks the singleton owner in its own narrowly scoped DB function.
authenticateHosted :: Connection -> T.Text -> IO (Maybe AccountContext)
authenticateHosted = authenticateUsing "SELECT account_id, session_expires_at FROM genesis.alpha_authenticate_session(?)"

authenticateUsing :: Query -> Connection -> T.Text -> IO (Maybe AccountContext)
authenticateUsing lookupQuery authConnection token =
  case fingerprintPresentedToken token of
    Nothing -> pure Nothing
    Just digest -> lookupActiveAccount lookupQuery authConnection digest

lookupActiveAccount :: Query -> Connection -> B.ByteString -> IO (Maybe AccountContext)
lookupActiveAccount lookupQuery authConnection digest = do
  matchingAccounts <-
    query
      authConnection
      lookupQuery
      (Only (Binary digest)) ::
      IO [(UUID, UTCTime)]
  pure $ case matchingAccounts of
    [(owner, expiry)] -> fmap (\account -> AccountContext account digest expiry) (mkAccountId (UUID.toText owner))
    _ -> Nothing

-- Must be called after owner context set and owner lock acquired by caller.
revalidateContext :: Connection -> AccountContext -> IO Bool
revalidateContext connection (AccountContext _ digest _) = do
  validity <-
    query
      connection
      "SELECT genesis.context_token_valid(?)"
      (Only (Binary digest)) ::
      IO [Only Bool]
  pure (validity == [Only True])

revokeToken :: Connection -> T.Text -> IO Bool
revokeToken = revokeUsing "SELECT genesis.revoke_token(?)"

revokeHostedToken :: Connection -> T.Text -> IO Bool
revokeHostedToken = revokeUsing "SELECT genesis.alpha_revoke_session(?)"

revokeUsing :: Query -> Connection -> T.Text -> IO Bool
revokeUsing revokeQuery authConnection token =
  case fingerprintPresentedToken token of
    Nothing -> pure False
    Just digest -> do
      revoked <-
        query
          authConnection
          revokeQuery
          (Only (Binary digest)) ::
          IO [Only Bool]
      pure (revoked == [Only True])
