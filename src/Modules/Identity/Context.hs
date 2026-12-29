{-# LANGUAGE OverloadedStrings #-}

module Modules.Identity.Context (AccountContext, authenticate, accountId, revalidateContext, revokeToken) where

import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple

-- Constructor and fingerprint are intentionally not exported. There is no
-- unchecked AccountId -> AccountContext function. Do not derive Show: opaque
-- credentials and credential fingerprints must never appear in logs.
data AccountContext = AccountContext AccountId B.ByteString

accountId :: AccountContext -> AccountId
accountId (AccountContext a _) = a

fingerprint :: T.Text -> Maybe B.ByteString
fingerprint raw
  | T.length raw == 64 && T.all allowed raw = Just (BA.convert (hash (TE.encodeUtf8 raw) :: Digest SHA256))
  | otherwise = Nothing
  where
    allowed c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_'

-- Caller supplies dedicated auth-role connection, not manuscript role.
authenticate :: Connection -> T.Text -> IO (Maybe AccountContext)
authenticate c raw = case fingerprint raw of
  Nothing -> pure Nothing
  Just digest -> do
    rows <- query c "SELECT owner_id FROM genesis.auth_sessions WHERE token_hash=? AND revoked_at IS NULL AND expires_at>clock_timestamp() AND last_seen_at>clock_timestamp()-interval '7 days'" (Only (Binary digest)) :: IO [Only UUID]
    pure $ case rows of [Only owner] -> fmap (`AccountContext` digest) (mkAccountId (UUID.toText owner)); _ -> Nothing

-- Must be called after owner context set and owner lock acquired by caller.
revalidateContext :: Connection -> AccountContext -> IO Bool
revalidateContext c (AccountContext _ digest) = do
  rows <- query c "SELECT genesis.context_token_valid(?)" (Only (Binary digest)) :: IO [Only Bool]
  pure (rows == [Only True])

revokeToken :: Connection -> T.Text -> IO Bool
revokeToken c raw = case fingerprint raw of
  Nothing -> pure False
  Just digest -> do
    rows <- query c "SELECT genesis.revoke_token(?)" (Only (Binary digest)) :: IO [Only Bool]
    pure (rows == [Only True])
