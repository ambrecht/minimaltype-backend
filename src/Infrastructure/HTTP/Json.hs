{-# LANGUAGE OverloadedStrings #-}

module Infrastructure.HTTP.Json (decodeArchiveRequest) where

import Core.Error
import Core.Types
import Data.Aeson (Value (..), withObject, (.:))
import Data.Aeson.Decoding (toEitherValue)
import Data.Aeson.Decoding.ByteString (bsToTokens)
import qualified Data.Aeson.Decoding.Tokens as JsonToken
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

decodeArchiveRequest :: B.ByteString -> T.Text -> Either DomainError ArchiveRequest
decodeArchiveRequest raw header
  | B.length raw > 13 * 1024 * 1024 = Left OriginalTooLarge
  | otherwise = do
      _ <- either (const (Left InvalidUnicode)) Right (TE.decodeUtf8' raw)
      value <- decodeFlatArchiveObject raw
      (sid, op, t, start, completed) <- either (const (Left InvalidJson)) Right (parseEither fields value)
      session <- maybe (Left InvalidJson) Right (mkSessionId sid)
      operation <- maybe (Left InvalidJson) Right (mkOperationId op)
      if UUID.toText (sessionUUID session) /= sid || UUID.toText (operationUUID operation) /= op || op /= header
        then Left InvalidJson
        else do
          o <- mkOriginal t
          started <- traverse instant start
          ended <- instant completed
          validateRequest (ArchiveRequest session operation o started ended)
  where
    fields :: Value -> Parser (T.Text, T.Text, T.Text, Maybe T.Text, T.Text)
    fields = withObject "ArchiveRequest" $ \v -> do
      if S.fromList (KM.keys v) /= S.fromList ["sessionId", "operationId", "schemaVersion", "text", "startedAt", "completedAt"] then fail "unexpected keys" else pure ()
      schema <- v .: "schemaVersion" :: Parser Int
      if schema /= 1 then fail "schema version" else pure ()
      (,,,,) <$> v .: "sessionId" <*> v .: "operationId" <*> v .: "text" <*> v .: "startedAt" <*> v .: "completedAt"
    instant :: T.Text -> Either DomainError UTCTime
    instant x = case parseTimeM True defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ" (T.unpack x) of
      Just u | T.pack (formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ" u) == x -> Right u
      _ -> Left InvalidTimestamp

-- Aeson 2.2 removed the old Data.Aeson.Parser API. The public token interface
-- is available in both approved native and target versions. A default Value
-- decoder hides duplicate keys; examine decoded keys before inserting them.
-- Archive v1 admits only one bounded flat object with six scalar fields.
decodeFlatArchiveObject :: B.ByteString -> Either DomainError Value
decodeFlatArchiveObject body =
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
