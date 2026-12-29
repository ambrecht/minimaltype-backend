{-# LANGUAGE OverloadedStrings #-}

module Infrastructure.HTTP.Json (decodeArchiveRequest, decodeSingleStringField, decodeStructuredJson) where

import Core.Error
import Core.Types
import Data.Aeson (Value (..), toJSON, withObject, (.:))
import Data.Aeson.Decoding (toEitherValue)
import Data.Aeson.Decoding.ByteString (bsToTokens)
import qualified Data.Aeson.Decoding.Tokens as JsonToken
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import qualified Data.Set as S
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)
import Data.Time.Format (defaultTimeLocale, formatTime, parseTimeM)
import qualified Data.UUID as UUID
import Modules.Writing.Domain

-- This transport record contains unverified wire values, never authority.
data ArchiveWireFields = ArchiveWireFields
  { wireSessionId :: T.Text,
    wireOperationId :: T.Text,
    wireOriginalText :: T.Text,
    wireStartedAt :: Maybe T.Text,
    wireCompletedAt :: T.Text
  }

decodeArchiveRequest :: B.ByteString -> T.Text -> Either DomainError ArchiveRequest
decodeArchiveRequest body idempotencyHeader
  | B.length body > 13 * 1024 * 1024 = Left OriginalTooLarge
  | otherwise = do
      json <- decodeStrictJson body
      fields <- either (const (Left InvalidJson)) Right (parseEither readArchiveFields json)
      (session, operation) <- validateWireIdentities idempotencyHeader fields
      original <- mkOriginal (wireOriginalText fields)
      started <- traverse parseCanonicalInstant (wireStartedAt fields)
      completed <- parseCanonicalInstant (wireCompletedAt fields)
      validateRequest (ArchiveRequest session operation original started completed)

decodeStrictJson :: B.ByteString -> Either DomainError Value
decodeStrictJson body = do
  _ <- either (const (Left InvalidUnicode)) Right (TE.decodeUtf8' body)
  decodeFlatObject body

-- Login request/redeem are one-field wire objects. Never use a default
-- decoder that silently discards duplicate keys.
decodeSingleStringField :: T.Text -> B.ByteString -> Either DomainError T.Text
decodeSingleStringField expectedKey body = do
  json <- decodeStrictJson body
  case json of
    Object fields
      | KM.size fields == 1,
        Just (String value) <- KM.lookup (Key.fromText expectedKey) fields ->
          Right value
    _ -> Left InvalidJson

readArchiveFields :: Value -> Parser ArchiveWireFields
readArchiveFields = withObject "ArchiveRequest" $ \object -> do
  let expectedKeys =
        S.fromList
          ["sessionId", "operationId", "schemaVersion", "text", "startedAt", "completedAt"]
  if S.fromList (KM.keys object) /= expectedKeys
    then fail "unexpected keys"
    else pure ()
  schema <- object .: "schemaVersion" :: Parser Int
  if schema /= 1
    then fail "schema version"
    else pure ()
  ArchiveWireFields
    <$> object .: "sessionId"
    <*> object .: "operationId"
    <*> object .: "text"
    <*> object .: "startedAt"
    <*> object .: "completedAt"

validateWireIdentities ::
  T.Text ->
  ArchiveWireFields ->
  Either DomainError (SessionId, OperationId)
validateWireIdentities idempotencyHeader fields = do
  session <- maybe (Left InvalidJson) Right (mkSessionId (wireSessionId fields))
  operation <- maybe (Left InvalidJson) Right (mkOperationId (wireOperationId fields))
  let canonicalSession = UUID.toText (sessionUUID session)
      canonicalOperation = UUID.toText (operationUUID operation)
  if canonicalSession /= wireSessionId fields
    || canonicalOperation /= wireOperationId fields
    || canonicalOperation /= idempotencyHeader
    then Left InvalidJson
    else Right (session, operation)

parseCanonicalInstant :: T.Text -> Either DomainError UTCTime
parseCanonicalInstant wireInstant =
  case parseTimeM True defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ" (T.unpack wireInstant) of
    Just instant
      | T.pack (formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" instant) == wireInstant ->
          Right instant
    _ -> Left InvalidTimestamp

-- Aeson 2.2 removed the old Data.Aeson.Parser API. The public token interface
-- is available in both approved native and target versions. A default Value
-- decoder hides duplicate keys; examine decoded keys before inserting them.
-- Both reviewed transport codecs admit bounded, flat objects with scalar fields.
decodeFlatObject :: B.ByteString -> Either DomainError Value
decodeFlatObject body =
  case bsToTokens body of
    JsonToken.TkRecordOpen fields -> readObjectFields KM.empty fields
    _ -> Left InvalidJson

readObjectFields ::
  KM.KeyMap Value ->
  JsonToken.TkRecord B.ByteString String ->
  Either DomainError Value
readObjectFields fields remaining =
  case remaining of
    JsonToken.TkPair key tokens
      | KM.member key fields -> Left InvalidJson
      | KM.size fields >= 6 -> Left InvalidJson
      | otherwise -> do
          (value, nextFields) <- readScalarField tokens
          readObjectFields (KM.insert key value fields) nextFields
    JsonToken.TkRecordEnd trailing
      | B.all isJsonWhitespace trailing -> Right (Object fields)
    _ -> Left InvalidJson
  where
    isJsonWhitespace byte = byte == 32 || byte == 9 || byte == 10 || byte == 13

readScalarField ::
  JsonToken.Tokens (JsonToken.TkRecord B.ByteString String) String ->
  Either DomainError (Value, JsonToken.TkRecord B.ByteString String)
readScalarField tokens =
  case tokens of
    JsonToken.TkArrayOpen _ -> Left InvalidJson
    JsonToken.TkRecordOpen _ -> Left InvalidJson
    _ -> either (const (Left InvalidJson)) Right (toEitherValue tokens)

-- Alpha passkey DTOs permit one nested credential object and a bounded
-- transports array. Reject duplicate keys at every level before Aeson inserts
-- fields into a KeyMap. Leave the established flat archive/login codec intact.
decodeStructuredJson :: B.ByteString -> Either DomainError Value
decodeStructuredJson body = do
  _ <- either (const (Left InvalidUnicode)) Right (TE.decodeUtf8' body)
  (value, trailing) <- readStructuredValue 0 (bsToTokens body)
  case value of
    Object _ | B.all (\byte -> byte == 9 || byte == 10 || byte == 13 || byte == 32) trailing -> Right value
    _ -> Left InvalidJson

readStructuredValue :: Int -> JsonToken.Tokens continuation String -> Either DomainError (Value, continuation)
readStructuredValue depth tokens
  | depth > 3 = Left InvalidJson
  | otherwise = case tokens of
      JsonToken.TkRecordOpen fields -> readStructuredObject depth KM.empty fields
      JsonToken.TkArrayOpen items -> readStructuredArray depth [] items
      _ -> either (const (Left InvalidJson)) Right (toEitherValue tokens)

readStructuredObject :: Int -> KM.KeyMap Value -> JsonToken.TkRecord continuation String -> Either DomainError (Value, continuation)
readStructuredObject depth fields remaining = case remaining of
  JsonToken.TkPair key tokens
    | KM.member key fields || KM.size fields >= 8 -> Left InvalidJson
    | otherwise -> do
        (value, next) <- readStructuredValue (depth + 1) tokens
        readStructuredObject depth (KM.insert key value fields) next
  JsonToken.TkRecordEnd trailing -> Right (Object fields, trailing)
  _ -> Left InvalidJson

readStructuredArray :: Int -> [Value] -> JsonToken.TkArray continuation String -> Either DomainError (Value, continuation)
readStructuredArray depth accumulated remaining = case remaining of
  JsonToken.TkItem tokens
    | length accumulated >= 8 -> Left InvalidJson
    | otherwise -> do
        (value, next) <- readStructuredValue (depth + 1) tokens
        readStructuredArray depth (value : accumulated) next
  JsonToken.TkArrayEnd trailing -> Right (toJSON (reverse accumulated), trailing)
  _ -> Left InvalidJson
