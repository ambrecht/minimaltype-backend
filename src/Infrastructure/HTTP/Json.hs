{-# LANGUAGE OverloadedStrings #-}

module Infrastructure.HTTP.Json (decodeArchiveRequest) where

import Core.Error
import Core.Types
import Data.Aeson (Value (..), withObject, (.:))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Parser (jsonNoDup')
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.Attoparsec.ByteString.Char8 as A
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
      -- Aeson 2.1.2.1 rejects malformed escaped UTF-16 (tested); no-duplicate
      -- parser also rejects escape-equivalent duplicate keys. Require full input.
      value <- either (const (Left InvalidJson)) Right (A.parseOnly (jsonNoDup' <* A.skipSpace <* A.endOfInput) raw)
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
