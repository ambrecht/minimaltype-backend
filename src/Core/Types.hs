{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE OverloadedStrings #-}
module Core.Types
  ( AccountId, SessionId, OperationId, mkAccountId, mkSessionId, mkOperationId
  , accountUUID, sessionUUID, operationUUID, AccountContext, verifiedAccount, accountId
  ) where
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Data.Text (Text)
newtype AccountId = AccountId UUID deriving (Eq, Ord, Show)
newtype SessionId = SessionId UUID deriving (Eq, Ord, Show)
newtype OperationId = OperationId UUID deriving (Eq, Ord, Show)
mkAccountId :: Text -> Maybe AccountId
mkAccountId = fmap AccountId . UUID.fromText
mkSessionId :: Text -> Maybe SessionId
mkSessionId = fmap SessionId . UUID.fromText
mkOperationId :: Text -> Maybe OperationId
mkOperationId = fmap OperationId . UUID.fromText
accountUUID :: AccountId -> UUID
accountUUID (AccountId x)=x
sessionUUID :: SessionId -> UUID
sessionUUID (SessionId x)=x
operationUUID :: OperationId -> UUID
operationUUID (OperationId x)=x
-- Only an authentication service may call this boundary constructor. The HTTP
-- foundation exposes no private endpoint until a real token verifier exists.
newtype AccountContext = AccountContext AccountId
verifiedAccount :: AccountId -> AccountContext
verifiedAccount = AccountContext
accountId :: AccountContext -> AccountId
accountId (AccountContext a)=a
