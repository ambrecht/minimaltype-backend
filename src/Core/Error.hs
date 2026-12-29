module Core.Error (DomainError (..)) where

data DomainError
  = EmptyOriginal
  | OriginalTooLarge
  | InvalidUnicode
  | InvalidTimestamp
  | InvalidJson
  | WrongAccount
  | InvalidCredential
  | AdditionalAuthorizationRequired
  | OperationConflict
  | SessionTrashed
  | SessionPurged
  | AccountUnavailable
  | CloudNotEntitled
  | UnexpectedStorage
  deriving (Eq, Show)
