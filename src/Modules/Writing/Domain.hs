{-# LANGUAGE OverloadedStrings #-}

module Modules.Writing.Domain
  ( Original,
    mkOriginal,
    originalBytes,
    originalText,
    utf16Units,
    originalDigest,
    searchProjection,
    ArchiveRequest (..),
    validateRequest,
    ArchiveReceipt (..),
  )
where

import Core.Error
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.ByteString as B
import Data.Char (ord)
import Data.Int (Int64)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime)

data Original = Original T.Text B.ByteString Int deriving (Eq)

mkOriginal :: T.Text -> Either DomainError Original
mkOriginal text
  | T.null text = Left EmptyOriginal
  | T.any isSurrogateCodePoint text = Left InvalidUnicode
  | codeUnits > 2000000 = Left OriginalTooLarge
  | B.length exactBytes > 6000000 = Left OriginalTooLarge
  | otherwise = Right (Original text exactBytes codeUnits)
  where
    codeUnits = T.foldl' countUtf16CodeUnit 0 text
    exactBytes = TE.encodeUtf8 text

isSurrogateCodePoint :: Char -> Bool
isSurrogateCodePoint character =
  let codePoint = ord character
   in codePoint >= 0xd800 && codePoint <= 0xdfff

countUtf16CodeUnit :: Int -> Char -> Int
countUtf16CodeUnit total character =
  total + if ord character > 0xffff then 2 else 1

originalText :: Original -> T.Text
originalText (Original text _ _) = text

originalBytes :: Original -> B.ByteString
originalBytes (Original _ exactBytes _) = exactBytes

utf16Units :: Original -> Int
utf16Units (Original _ _ codeUnits) = codeUnits

originalDigest :: Original -> T.Text
originalDigest = T.pack . show . (hash :: B.ByteString -> Digest SHA256) . originalBytes

searchProjection :: Original -> T.Text
searchProjection = T.map (\c -> if c == '\0' then '\xfffd' else c) . originalText

data ArchiveRequest = ArchiveRequest
  { arSession :: SessionId,
    arOperation :: OperationId,
    arOriginal :: Original,
    arStarted :: Maybe UTCTime,
    arCompleted :: UTCTime
  }

validateRequest :: ArchiveRequest -> Either DomainError ArchiveRequest
validateRequest request
  | maybe False (> arCompleted request) (arStarted request) = Left InvalidTimestamp
  | otherwise = Right request

data ArchiveReceipt = ArchiveReceipt
  { receiptAccount :: AccountId,
    receiptSession :: SessionId,
    receiptOperation :: OperationId,
    receiptDigest :: T.Text,
    receiptCompleted :: UTCTime,
    receiptSequence :: Int64
  }
  deriving (Eq, Show)
