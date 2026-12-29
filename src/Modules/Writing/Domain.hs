{-# LANGUAGE OverloadedStrings #-}
module Modules.Writing.Domain
  ( Original, mkOriginal, originalBytes, originalText, utf16Units, originalDigest, searchProjection
  , ArchiveRequest(..), validateRequest, ArchiveReceipt(..), receiptValue, requestFingerprint
  ) where
import Core.Error
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import Data.Aeson (Value, object, (.=), encode, toJSON)
import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Char (ord)
import Data.Time (UTCTime)
import Data.Time.Format (formatTime, defaultTimeLocale)
import qualified Data.UUID as UUID
import Data.Int (Int64)

data Original = Original T.Text B.ByteString Int deriving (Eq)
mkOriginal :: T.Text -> Either DomainError Original
mkOriginal t
  | T.null t = Left EmptyOriginal
  | T.any (\c -> let n=ord c in n>=0xd800 && n<=0xdfff) t = Left InvalidUnicode
  | units>2000000 || B.length bytes>6000000 = Left OriginalTooLarge
  | otherwise = Right (Original t bytes units)
 where units=T.foldl' (\n c -> n+if ord c>0xffff then 2 else 1) 0 t
       bytes=TE.encodeUtf8 t
originalText :: Original -> T.Text
originalText (Original t _ _)=t
originalBytes :: Original -> B.ByteString
originalBytes (Original _ b _)=b
utf16Units :: Original -> Int
utf16Units (Original _ _ n)=n
originalDigest :: Original -> T.Text
originalDigest = T.pack . show . (hash :: B.ByteString -> Digest SHA256) . originalBytes
searchProjection :: Original -> T.Text
searchProjection = T.map (\c -> if c=='\0' then '\xfffd' else c) . originalText

data ArchiveRequest = ArchiveRequest { arSession :: SessionId, arOperation :: OperationId, arOriginal :: Original, arStarted :: Maybe UTCTime, arCompleted :: UTCTime }
validateRequest :: ArchiveRequest -> Either DomainError ArchiveRequest
validateRequest r | maybe False (>arCompleted r) (arStarted r)=Left InvalidTimestamp
                  | otherwise=Right r
-- Fixed schema has only ASCII keys and strings, null, and integer 1.
-- Serialize sorted ASCII keys and canonical UTF-8 scalar strings (Aeson).
-- Golden byte comparison against the shared fixture covers the subset of JCS
-- this schema uses. There is no client-supplied digest or authorization here.
requestFingerprint :: ArchiveRequest -> B.ByteString
requestFingerprint r = BA.convert (hash canonical :: Digest SHA256)
 where canonical=B.concat ["{",B.intercalate "," (map field fields),"}"]
       field (k,v)=L.toStrict(encode(k::T.Text))<>":"<>L.toStrict(encode v)
       fields=[("completedAt",toJSON(stamp(arCompleted r))),
               ("operationId",toJSON(UUID.toText(operationUUID(arOperation r)))),
               ("operationKind",toJSON("archive"::T.Text)),
               ("schemaVersion",toJSON(1::Int)),
               ("sessionId",toJSON(UUID.toText(sessionUUID(arSession r)))),
               ("startedAt",toJSON(fmap stamp(arStarted r))),
               ("text",toJSON(originalText(arOriginal r)))]
       stamp = formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ"

data ArchiveReceipt=ArchiveReceipt { receiptAccount :: AccountId, receiptSession :: SessionId, receiptOperation :: OperationId, receiptDigest :: T.Text, receiptCompleted :: UTCTime, receiptSequence :: Int64 } deriving (Eq, Show)
receiptValue :: ArchiveReceipt -> Value
receiptValue r=object ["accountId" .= UUID.toText(accountUUID(receiptAccount r)), "sessionId" .= UUID.toText(sessionUUID(receiptSession r)), "operationId" .= UUID.toText(operationUUID(receiptOperation r)), "schemaVersion" .= (1::Int), "textSha256" .= receiptDigest r, "completedAt" .= stamp(receiptCompleted r), "originalRevision" .= ("1"::T.Text), "changeSequence" .= show(receiptSequence r), "result" .= ("archived"::T.Text)]
 where stamp= formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ"
