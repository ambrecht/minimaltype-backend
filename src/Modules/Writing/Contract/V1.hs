{-# LANGUAGE OverloadedStrings #-}

module Modules.Writing.Contract.V1 (receiptValue, requestFingerprint, sessionValue) where

import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import Data.Aeson (Value, encode, object, toJSON, (.=))
import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import qualified Data.Text as T
import Data.Time (UTCTime)
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Data.UUID as UUID
import Modules.Writing.Domain
import Modules.Writing.ReadModel

-- The approved fingerprint is a sorted-key serialization of exact immutable
-- fields. This is the contract's fixed JCS subset, not a general JSON canonicalizer.
requestFingerprint :: ArchiveRequest -> B.ByteString
requestFingerprint request =
  BA.convert (hash (canonicalRequestBytes request) :: Digest SHA256)

canonicalRequestBytes :: ArchiveRequest -> B.ByteString
canonicalRequestBytes request =
  B.concat ["{", B.intercalate "," (map encodeField sortedFields), "}"]
  where
    encodeField (key, value) =
      L.toStrict (encode (key :: T.Text)) <> ":" <> L.toStrict (encode value)
    sortedFields =
      [ ("completedAt", toJSON (formatWireInstant (arCompleted request))),
        ("operationId", toJSON (UUID.toText (operationUUID (arOperation request)))),
        ("operationKind", toJSON ("archive" :: T.Text)),
        ("schemaVersion", toJSON (1 :: Int)),
        ("sessionId", toJSON (UUID.toText (sessionUUID (arSession request)))),
        ("startedAt", toJSON (fmap formatWireInstant (arStarted request))),
        ("text", toJSON (originalText (arOriginal request)))
      ]

receiptValue :: ArchiveReceipt -> Value
receiptValue receipt =
  object
    [ "accountId" .= UUID.toText (accountUUID (receiptAccount receipt)),
      "sessionId" .= UUID.toText (sessionUUID (receiptSession receipt)),
      "operationId" .= UUID.toText (operationUUID (receiptOperation receipt)),
      "schemaVersion" .= (1 :: Int),
      "textSha256" .= receiptDigest receipt,
      "completedAt" .= formatWireInstant (receiptCompleted receipt),
      "originalRevision" .= ("1" :: T.Text),
      "changeSequence" .= show (receiptSequence receipt),
      "result" .= ("archived" :: T.Text)
    ]

formatWireInstant :: UTCTime -> String
formatWireInstant = formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ"

sessionValue :: ArchivedSession -> Value
sessionValue session =
  object
    [ "accountId" .= UUID.toText (accountUUID (archivedAccount session)),
      "sessionId" .= UUID.toText (sessionUUID (archivedSession session)),
      "schemaVersion" .= (1 :: Int),
      "text" .= originalText (archivedOriginal session),
      "textSha256" .= originalDigest (archivedOriginal session),
      "startedAt" .= fmap formatWireInstant (archivedStartedAt session),
      "completedAt" .= formatWireInstant (archivedCompletedAt session),
      "archivedAt" .= formatWireInstant (archivedAt session),
      "lifecycleRevision" .= show (archivedLifecycleRevision session),
      "trashedAt" .= fmap formatWireInstant (archivedTrashedAt session),
      "metadata" .= metadataValue (archivedMetadata session)
    ]

metadataValue :: SessionMetadata -> Value
metadataValue metadata =
  object
    [ "title" .= metadataTitle metadata,
      "tags" .= metadataTags metadata,
      "status" .= statusValue (metadataStatus metadata)
    ]
  where
    statusValue :: SessionStatus -> T.Text
    statusValue Draft = "draft"
    statusValue InProgress = "in_progress"
    statusValue Revised = "revised"
    statusValue Final = "final"
