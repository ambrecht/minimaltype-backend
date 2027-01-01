{-# LANGUAGE OverloadedStrings #-}

-- Disabled original-only export wire model. Immutable bytes and descriptor
-- commitments are distinct from the existing frozen mutable s1 snapshot.
module Modules.Sync.OriginalExit
  ( OriginalExitLimits,
    mkOriginalExitLimits,
    exitRawByteLimit,
    exitFragmentLimit,
    defaultOriginalExitLimits,
    maximumOriginalExitEncodedBytes,
    originalExitLifetime,
    OriginalDescriptor (..),
    OriginalFragment (..),
    OriginalExitContinuation (..),
    OriginalExitPage (..),
    sha256Bytes,
    digestHex,
    descriptorLeaf,
    manifestSeed,
    manifestStep,
    originalExitPageValue,
  )
where

import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.Aeson as JSON
import qualified Data.ByteArray as BA
import Data.ByteArray.Encoding (Base (Base16, Base64URLUnpadded), convertToBase)
import qualified Data.ByteString as B
import Data.Int (Int64)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime, toGregorian, utctDay)
import Data.Time.Format (defaultTimeLocale, formatTime)
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Text.Printf (printf)

-- Internal experiment only; never caller-controlled HTTP page sizing.
data OriginalExitLimits = OriginalExitLimits
  { exitRawByteLimit :: Int64,
    exitFragmentLimit :: Int
  }

mkOriginalExitLimits :: Int64 -> Int -> Maybe OriginalExitLimits
mkOriginalExitLimits bytes fragments
  | bytes >= 1 && bytes <= 256 * 1024 && fragments >= 1 && fragments <= 100 = Just (OriginalExitLimits bytes fragments)
  | otherwise = Nothing

defaultOriginalExitLimits :: OriginalExitLimits
defaultOriginalExitLimits = OriginalExitLimits (256 * 1024) 100

maximumOriginalExitEncodedBytes, originalExitLifetime :: Int64
maximumOriginalExitEncodedBytes = 512 * 1024
originalExitLifetime = 60 * 60

-- Only immutable original fields, no mutable lifecycle/title/tags/REFINE.
-- Raw digest is exactly 32 bytes; validation occurs in the persistence path.
data OriginalDescriptor = OriginalDescriptor
  { exitSession :: SessionId,
    exitSequence :: Int64,
    exitSchemaVersion :: Int,
    exitByteLength :: Int64,
    exitUtf16Units :: Int,
    exitOriginalDigest :: B.ByteString,
    exitStartedAt :: Maybe UTCTime,
    exitCompletedAt :: UTCTime,
    exitArchivedAt :: UTCTime
  }

data OriginalFragment = OriginalFragment
  { exitDescriptor :: OriginalDescriptor,
    exitFragmentOffset :: Int64,
    exitFragmentBytes :: B.ByteString
  }

data OriginalExitContinuation = OriginalExitMore T.Text | OriginalExitDone T.Text deriving (Eq)

data OriginalExitPage = OriginalExitPage
  { exitPageAccount :: AccountId,
    exitPageEpoch :: UUID,
    exitPageHighWater :: Int64,
    exitPageMaximumSequence :: Int64,
    exitPageTotalCount :: Int64,
    exitPageCompletedCount :: Int64,
    exitPageChain :: B.ByteString,
    exitPageFragments :: [OriginalFragment],
    exitPageContinuation :: OriginalExitContinuation
  }

sha256Bytes :: B.ByteString -> B.ByteString
sha256Bytes bytes = BA.convert (hash bytes :: Digest SHA256)

digestHex :: B.ByteString -> T.Text
digestHex = TE.decodeUtf8 . (convertToBase Base16 :: B.ByteString -> B.ByteString)

base64Url :: B.ByteString -> T.Text
base64Url = TE.decodeUtf8 . (convertToBase Base64URLUnpadded :: B.ByteString -> B.ByteString)

number :: (Show a) => a -> T.Text
number = T.pack . show

-- PostgreSQL finite timestamps use microsecond precision. Ordinary years
-- 0000..9999 retain four digits; other astronomical Gregorian years use a
-- signed six-digit expanded ISO-style year (not ordinary RFC3339).
timeText :: UTCTime -> T.Text
timeText instant = yearText <> T.pack (formatTime defaultTimeLocale "-%m-%dT%H:%M:%S%6QZ" instant)
  where
    (year, _, _) = toGregorian (utctDay instant)
    yearText
      | year >= 0 && year <= 9999 = T.pack (printf "%04d" year)
      | otherwise = (if year < 0 then "-" else "+") <> T.pack (printf "%06d" (abs year))

-- Fixed, canonical NUL-delimited ASCII fields; all descriptors are bounded
-- UUID/decimal/digest/UTC values, never free text. Separate hash domains.
framed :: [T.Text] -> B.ByteString
framed = TE.encodeUtf8 . T.intercalate "\0"

descriptorLeaf :: OriginalDescriptor -> B.ByteString
descriptorLeaf item =
  sha256Bytes $
    "minimaltype.export.original-record.v2\0"
      <> framed
        [ UUID.toText (sessionUUID (exitSession item)),
          number (exitSequence item),
          number (exitSchemaVersion item),
          number (exitByteLength item),
          number (exitUtf16Units item),
          digestHex (exitOriginalDigest item),
          maybe "-" timeText (exitStartedAt item),
          timeText (exitCompletedAt item),
          timeText (exitArchivedAt item)
        ]

manifestSeed :: AccountId -> UUID -> Int64 -> Int64 -> Int64 -> B.ByteString
manifestSeed owner epoch highWater totalCount maxSequence =
  sha256Bytes $
    "minimaltype.export.original-manifest.v2\0"
      <> framed
        [UUID.toText (accountUUID owner), UUID.toText epoch, number highWater, number totalCount, number maxSequence]

manifestStep :: B.ByteString -> OriginalDescriptor -> B.ByteString
manifestStep previous item = sha256Bytes ("minimaltype.export.original-chain.v2\0" <> previous <> descriptorLeaf item)

originalExitPageValue :: OriginalExitPage -> JSON.Value
originalExitPageValue page =
  JSON.object
    [ "schemaVersion" JSON..= (2 :: Int),
      "accountId" JSON..= UUID.toText (accountUUID (exitPageAccount page)),
      "epoch" JSON..= UUID.toText (exitPageEpoch page),
      "highWater" JSON..= number (exitPageHighWater page),
      "maximumOriginalSequence" JSON..= number (exitPageMaximumSequence page),
      "totalOriginals" JSON..= number (exitPageTotalCount page),
      "completedOriginals" JSON..= number (exitPageCompletedCount page),
      "chainSha256" JSON..= digestHex (exitPageChain page),
      "fragments" JSON..= map fragmentValue (exitPageFragments page),
      "nextPage" JSON..= next,
      "completion" JSON..= complete
    ]
  where
    (next, complete) = case exitPageContinuation page of
      OriginalExitMore token -> (Just token, Nothing)
      OriginalExitDone receipt -> (Nothing, Just receipt)

fragmentValue :: OriginalFragment -> JSON.Value
fragmentValue fragment =
  JSON.object
    [ "sessionId" JSON..= UUID.toText (sessionUUID (exitSession item)),
      "archiveSequence" JSON..= number (exitSequence item),
      "schemaVersion" JSON..= exitSchemaVersion item,
      "byteLength" JSON..= exitByteLength item,
      "utf16Units" JSON..= exitUtf16Units item,
      "textSha256" JSON..= digestHex (exitOriginalDigest item),
      "startedAt" JSON..= fmap timeText (exitStartedAt item),
      "completedAt" JSON..= timeText (exitCompletedAt item),
      "archivedAt" JSON..= timeText (exitArchivedAt item),
      "offset" JSON..= exitFragmentOffset fragment,
      "bytesBase64Url" JSON..= base64Url (exitFragmentBytes fragment),
      "fragmentSha256" JSON..= digestHex (sha256Bytes (exitFragmentBytes fragment))
    ]
  where
    item = exitDescriptor fragment
