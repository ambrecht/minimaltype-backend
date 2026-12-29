{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE OverloadedStrings #-}

module Core.Types
  ( AccountId,
    SessionId,
    OperationId,
    mkAccountId,
    mkSessionId,
    mkOperationId,
    accountUUID,
    sessionUUID,
    operationUUID,
  )
where

import Data.Text (Text)
import Data.UUID (UUID)
import qualified Data.UUID as UUID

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
accountUUID (AccountId identifier) = identifier

sessionUUID :: SessionId -> UUID
sessionUUID (SessionId identifier) = identifier

operationUUID :: OperationId -> UUID
operationUUID (OperationId identifier) = identifier
