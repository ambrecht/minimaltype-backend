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
mkOriginal t
  | T.null t = Left EmptyOriginal
  | T.any (\c -> let n = ord c in n >= 0xd800 && n <= 0xdfff) t = Left InvalidUnicode
  | units > 2000000 || B.length bytes > 6000000 = Left OriginalTooLarge
  | otherwise = Right (Original t bytes units)
  where
    units = T.foldl' (\n c -> n + if ord c > 0xffff then 2 else 1) 0 t
    bytes = TE.encodeUtf8 t

originalText :: Original -> T.Text
originalText (Original t _ _) = t

originalBytes :: Original -> B.ByteString
originalBytes (Original _ b _) = b

utf16Units :: Original -> Int
utf16Units (Original _ _ n) = n

originalDigest :: Original -> T.Text
originalDigest = T.pack . show . (hash :: B.ByteString -> Digest SHA256) . originalBytes

searchProjection :: Original -> T.Text
searchProjection = T.map (\c -> if c == '\0' then '\xfffd' else c) . originalText

data ArchiveRequest = ArchiveRequest {arSession :: SessionId, arOperation :: OperationId, arOriginal :: Original, arStarted :: Maybe UTCTime, arCompleted :: UTCTime}

validateRequest :: ArchiveRequest -> Either DomainError ArchiveRequest
validateRequest r
  | maybe False (> arCompleted r) (arStarted r) = Left InvalidTimestamp
  | otherwise = Right r

data ArchiveReceipt = ArchiveReceipt {receiptAccount :: AccountId, receiptSession :: SessionId, receiptOperation :: OperationId, receiptDigest :: T.Text, receiptCompleted :: UTCTime, receiptSequence :: Int64} deriving (Eq, Show)
