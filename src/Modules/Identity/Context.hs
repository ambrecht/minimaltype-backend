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
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple

-- Only this module can construct an authenticated account capability.
-- Do not derive Show: opaque credentials and fingerprints must never appear in logs.
data AccountContext = AccountContext AccountId B.ByteString

accountId :: AccountContext -> AccountId
accountId (AccountContext authenticatedAccount _) = authenticatedAccount

credentialFingerprint :: T.Text -> Maybe B.ByteString
credentialFingerprint token
  | T.length token /= 64 = Nothing
  | not (T.all isBase64UrlCharacter token) = Nothing
  | otherwise = Just (BA.convert (hash (TE.encodeUtf8 token) :: Digest SHA256))
  where
    isBase64UrlCharacter character =
      (character >= 'a' && character <= 'z')
        || (character >= 'A' && character <= 'Z')
        || (character >= '0' && character <= '9')
        || character == '-'
        || character == '_'

-- Caller supplies dedicated auth-role connection, not manuscript role.
authenticate :: Connection -> T.Text -> IO (Maybe AccountContext)
authenticate authConnection token =
  case credentialFingerprint token of
    Nothing -> pure Nothing
    Just digest -> lookupActiveAccount authConnection digest

lookupActiveAccount :: Connection -> B.ByteString -> IO (Maybe AccountContext)
lookupActiveAccount authConnection digest = do
  matchingAccounts <-
    query
      authConnection
      "SELECT owner_id \
      \FROM genesis.auth_sessions \
      \WHERE token_hash = ? \
      \  AND revoked_at IS NULL \
      \  AND expires_at > clock_timestamp() \
      \  AND last_seen_at > clock_timestamp() - interval '7 days'"
      (Only (Binary digest)) ::
      IO [Only UUID]
  pure $ case matchingAccounts of
    [Only owner] -> fmap (`AccountContext` digest) (mkAccountId (UUID.toText owner))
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
  case credentialFingerprint token of
    Nothing -> pure False
    Just digest -> do
      revoked <-
        query
          authConnection
          "SELECT genesis.revoke_token(?)"
          (Only (Binary digest)) ::
          IO [Only Bool]
      pure (revoked == [Only True])
