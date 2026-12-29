{-# LANGUAGE OverloadedStrings #-}

module Modules.Writing.Contract.V1 (receiptValue, requestFingerprint) where

import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import Data.Aeson (Value, encode, object, toJSON, (.=))
import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import qualified Data.Text as T
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Data.UUID as UUID
import Modules.Writing.Domain

-- Fixed schema has only ASCII keys and strings, null, and integer 1.
-- Serialize sorted ASCII keys and canonical UTF-8 scalar strings (Aeson).
-- Golden byte comparison against the shared fixture covers the subset of JCS
-- this schema uses. There is no client-supplied digest or authorization here.
requestFingerprint :: ArchiveRequest -> B.ByteString
requestFingerprint r = BA.convert (hash canonical :: Digest SHA256)
  where
    canonical = B.concat ["{", B.intercalate "," (map field fields), "}"]
    field (k, v) = L.toStrict (encode (k :: T.Text)) <> ":" <> L.toStrict (encode v)
    fields =
      [ ("completedAt", toJSON (stamp (arCompleted r))),
        ("operationId", toJSON (UUID.toText (operationUUID (arOperation r)))),
        ("operationKind", toJSON ("archive" :: T.Text)),
        ("schemaVersion", toJSON (1 :: Int)),
        ("sessionId", toJSON (UUID.toText (sessionUUID (arSession r)))),
        ("startedAt", toJSON (fmap stamp (arStarted r))),
        ("text", toJSON (originalText (arOriginal r)))
      ]
    stamp = formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ"

receiptValue :: ArchiveReceipt -> Value
receiptValue r = object ["accountId" .= UUID.toText (accountUUID (receiptAccount r)), "sessionId" .= UUID.toText (sessionUUID (receiptSession r)), "operationId" .= UUID.toText (operationUUID (receiptOperation r)), "schemaVersion" .= (1 :: Int), "textSha256" .= receiptDigest r, "completedAt" .= stamp (receiptCompleted r), "originalRevision" .= ("1" :: T.Text), "changeSequence" .= show (receiptSequence r), "result" .= ("archived" :: T.Text)]
  where
    stamp = formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ"
