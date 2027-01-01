{-# LANGUAGE OverloadedStrings #-}

module Modules.Identity.Context
  ( AccountContext,
    authenticate,
    authenticateHosted,
    authenticateProduction,
    accountId,
    isProductionContext,
    accountSessionExpiresAt,
    revalidateContext,
    revokeToken,
    revokeHostedToken,
    revokeProductionContext,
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
data CredentialNamespace = Ordinary | HostedAlpha | Production

data AccountContext = AccountContext CredentialNamespace AccountId B.ByteString UTCTime

accountId :: AccountContext -> AccountId
accountId (AccountContext _ authenticatedAccount _ _) = authenticatedAccount

isProductionContext :: AccountContext -> Bool
isProductionContext (AccountContext Production _ _ _) = True
isProductionContext _ = False

accountSessionExpiresAt :: AccountContext -> UTCTime
accountSessionExpiresAt (AccountContext _ _ _ expiry) = expiry

-- Caller supplies dedicated auth-role connection, not manuscript role.
authenticate :: Connection -> T.Text -> IO (Maybe AccountContext)
authenticate = authenticateUsing Ordinary "SELECT account_id, session_expires_at FROM genesis.authenticate_session(?)"

-- Hosted runtime checks the singleton owner in its own narrowly scoped DB function.
authenticateHosted :: Connection -> T.Text -> IO (Maybe AccountContext)
authenticateHosted = authenticateUsing HostedAlpha "SELECT account_id, session_expires_at FROM genesis.alpha_authenticate_session(?)"

-- Disabled production capability; no ordinary or Alpha HTTP route uses it.
-- Caller must supply the narrow production bearer connection, not verifier.
authenticateProduction :: Connection -> T.Text -> IO (Maybe AccountContext)
authenticateProduction = authenticateUsing Production "SELECT account_id, session_expires_at FROM genesis.prod_authenticate_session(?)"

authenticateUsing :: CredentialNamespace -> Query -> Connection -> T.Text -> IO (Maybe AccountContext)
authenticateUsing namespace lookupQuery authConnection token =
  case fingerprintPresentedToken token of
    Nothing -> pure Nothing
    Just digest -> lookupActiveAccount namespace lookupQuery authConnection digest

lookupActiveAccount :: CredentialNamespace -> Query -> Connection -> B.ByteString -> IO (Maybe AccountContext)
lookupActiveAccount namespace lookupQuery authConnection digest = do
  matchingAccounts <-
    query
      authConnection
      lookupQuery
      (Only (Binary digest)) ::
      IO [(UUID, UTCTime)]
  pure $ case matchingAccounts of
    [(owner, expiry)] -> fmap (\account -> AccountContext namespace account digest expiry) (mkAccountId (UUID.toText owner))
    _ -> Nothing

-- Must be called after owner context set and owner lock acquired by caller.
revalidateContext :: Connection -> AccountContext -> IO Bool
revalidateContext connection (AccountContext namespace _ digest _) = do
  -- No fallback from an exact namespace to generic legacy validation.
  let statement = case namespace of
        Ordinary -> "SELECT genesis.context_token_valid(?)"
        HostedAlpha -> "SELECT genesis.alpha_context_token_valid(?)"
        Production -> "SELECT genesis.prod_context_token_valid(?)"
  validity <-
    query
      connection
      statement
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

-- Only an existing opaque production capability selects the owner and
-- digest. Generic/Alpha capabilities cannot be relabeled as production.
revokeProductionContext :: Connection -> AccountContext -> IO Bool
revokeProductionContext authConnection (AccountContext Production owner digest _) = do
  revoked <-
    query
      authConnection
      "SELECT genesis.prod_revoke_session(?,?)"
      (accountUUID owner, Binary digest) ::
      IO [Only Bool]
  pure (revoked == [Only True])
revokeProductionContext _ _ = pure False
