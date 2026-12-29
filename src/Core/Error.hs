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
  | CursorExpired
  | UnexpectedStorage
  deriving (Eq, Show)
