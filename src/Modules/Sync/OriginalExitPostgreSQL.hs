{-# LANGUAGE OverloadedStrings #-}

-- Disabled original-only exit with bounded keyset/fragment pages. No giant
-- materialized mutable-state manifest, public route or DB migration.
module Modules.Sync.OriginalExitPostgreSQL (readOriginalExitPage) where

import Control.Monad (unless, when)
import Core.Error
import Core.Types
import qualified Crypto.Hash as Hash
import qualified Data.Aeson as JSON
import qualified Data.ByteArray as BA
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as BL
import Data.Char (ord)
import Data.Int (Int64)
import qualified Data.List as List
import Data.Ratio (denominator, numerator)
import Data.Scientific (Scientific)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime (..), fromGregorianValid, secondsToDiffTime)
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple
import Database.PostgreSQL.Simple.Types (PGArray (..))
import Infrastructure.DB.Transaction
import Modules.Entitlements.Policy (Capability (ExportOwnArchive))
import Modules.Identity.Context
import Modules.Sync.Cursor
import Modules.Sync.OriginalExit
import Modules.Sync.PostgreSQL (loadEpochAndClock)
import Modules.Writing.Domain

readOriginalExitPage :: OriginalExitLimits -> Connection -> AccountContext -> AccountId -> CursorSecret -> Maybe T.Text -> IO (Either DomainError OriginalExitPage)
readOriginalExitPage limits connection context expected secret presented = asResult $
  withAuthorizedAccount connection context expected ExportOwnArchive SharedRead $ \active owner currentSequence -> do
    (epoch, now) <- loadEpochAndClock active owner
    claims <- establish active owner epoch now currentSequence
    (fragments, nextClaims) <- case exitPartial claims of
      Nothing -> freshPage limits active owner claims
      Just partial -> resumeFragment limits active owner claims partial
    when (originalExitComplete nextClaims) $ do
      (count, maximumSequence) <- retainedSummary active owner (exitHighWater nextClaims)
      unless (count == exitTotalCount nextClaims && maximumSequence == exitMaximumSequence nextClaims) (reject UnexpectedStorage)
    (finalEpoch, finalClock) <- loadEpochAndClock active owner
    unless (finalEpoch == epoch && finalClock < exitExpires nextClaims) (reject CursorExpired)
    valid <- revalidateContext active context
    unless valid (reject InvalidCredential)
    continuation <-
      either reject pure $
        if originalExitComplete nextClaims
          then OriginalExitDone <$> encodeOriginalExitCompletion secret nextClaims
          else OriginalExitMore <$> encodeOriginalExitPage secret nextClaims
    let page = OriginalExitPage expected epoch (exitHighWater nextClaims) (exitMaximumSequence nextClaims) (exitTotalCount nextClaims) (exitCompletedCount nextClaims) (exitChain nextClaims) fragments continuation
    -- Explicit worst-case raw/fragment/encoded envelope bounds. Empty page
    -- is legal only for an initially empty, complete export.
    unless (sum (map (fromIntegral . B.length . exitFragmentBytes) fragments) <= exitRawByteLimit limits && length fragments <= exitFragmentLimit limits && BL.length (JSON.encode (originalExitPageValue page)) <= maximumOriginalExitEncodedBytes && (not (null fragments) || (originalExitComplete nextClaims && exitTotalCount nextClaims == 0))) (reject UnexpectedStorage)
    pure page
  where
    establish active owner epoch now currentSequence = do
      when (currentSequence < 0 || now <= 0 || now > maxBound - originalExitLifetime) (reject UnexpectedStorage)
      case presented of
        Nothing -> do
          (count, maximumSequence) <- retainedSummary active owner currentSequence
          maybe (reject UnexpectedStorage) pure (mkOriginalExitClaims expected epoch currentSequence maximumSequence count 0 0 Nothing (manifestSeed expected epoch currentSequence count maximumSequence) (now + originalExitLifetime))
        Just token -> do
          claims <- either reject pure (decodeOriginalExitPage secret now token)
          unless (exitOwner claims == expected && exitEpoch claims == epoch && exitHighWater claims <= currentSequence) (reject CursorExpired)
          pure claims

-- Only count/max over the existing unique owner+archive_seq index. O(N)
-- database work at start/end; no manuscript bytes or unbounded application
-- collection, and no transaction or lock retained across pages.
retainedSummary :: Connection -> UUID -> Int64 -> IO (Int64, Int64)
retainedSummary connection owner frozen = do
  rows <- query connection "SELECT count(*),coalesce(max(archive_seq),0),EXISTS (SELECT 1 FROM genesis.purged_sessions p JOIN genesis.originals original USING(owner_id,session_id) WHERE p.owner_id=? AND original.archive_seq<=?) FROM genesis.originals WHERE owner_id=? AND archive_seq<=?" (owner, frozen, owner, frozen) :: IO [(Int64, Int64, Bool)]
  case rows of
    [(count, maximumSequence, False)] | count >= 0 && maximumSequence >= 0 && maximumSequence <= frozen -> pure (count, maximumSequence)
    _ -> reject UnexpectedStorage

-- Bounded descriptor-only ordered index window; no original bytea returned.
loadHeaders :: Connection -> UUID -> Int64 -> Int64 -> Int -> IO [OriginalDescriptor]
loadHeaders connection owner after frozen limit = do
  rows <- query connection "SELECT session_id,archive_seq,schema_version,octet_length(original_utf8)::bigint,utf16_units,original_sha256,CASE WHEN isfinite(started_at) THEN ARRAY[extract(year FROM started_at AT TIME ZONE 'UTC'),extract(month FROM started_at AT TIME ZONE 'UTC'),extract(day FROM started_at AT TIME ZONE 'UTC'),extract(hour FROM started_at AT TIME ZONE 'UTC'),extract(minute FROM started_at AT TIME ZONE 'UTC'),extract(second FROM started_at AT TIME ZONE 'UTC')] END,CASE WHEN isfinite(completed_at) THEN ARRAY[extract(year FROM completed_at AT TIME ZONE 'UTC'),extract(month FROM completed_at AT TIME ZONE 'UTC'),extract(day FROM completed_at AT TIME ZONE 'UTC'),extract(hour FROM completed_at AT TIME ZONE 'UTC'),extract(minute FROM completed_at AT TIME ZONE 'UTC'),extract(second FROM completed_at AT TIME ZONE 'UTC')] END,CASE WHEN isfinite(archived_at) THEN ARRAY[extract(year FROM archived_at AT TIME ZONE 'UTC'),extract(month FROM archived_at AT TIME ZONE 'UTC'),extract(day FROM archived_at AT TIME ZONE 'UTC'),extract(hour FROM archived_at AT TIME ZONE 'UTC'),extract(minute FROM archived_at AT TIME ZONE 'UTC'),extract(second FROM archived_at AT TIME ZONE 'UTC')] END,(EXISTS (SELECT 1 FROM genesis.purged_sessions p WHERE p.owner_id=o.owner_id AND p.session_id=o.session_id) OR NOT isfinite(completed_at) OR NOT isfinite(archived_at) OR (started_at IS NOT NULL AND NOT isfinite(started_at))) FROM genesis.originals o WHERE owner_id=? AND archive_seq>? AND archive_seq<=? ORDER BY archive_seq LIMIT ?" (owner, after, frozen, limit) :: IO [(UUID, Int64, Int, Int64, Int, B.ByteString, Maybe (PGArray Scientific), Maybe (PGArray Scientific), Maybe (PGArray Scientific), Bool)]
  unless (length rows <= limit) (reject UnexpectedStorage)
  descriptors <- traverse decodeHeader rows
  let sequences = map exitSequence descriptors
  unless (and (zipWith (<) (after : sequences) sequences) && all (<= frozen) sequences) (reject UnexpectedStorage)
  pure descriptors
  where
    decodeHeader (session, sequenceNo, schema, byteLength, units, digest, startedParts, completedParts, archivedParts, invalid) = do
      unless (not invalid && sequenceNo > 0 && schema == 1 && byteLength >= 1 && byteLength <= 6000000 && units >= 1 && units <= 2000000 && B.length digest == 32) (reject UnexpectedStorage)
      started <- traverse exactInstant startedParts
      completed <- maybe (reject UnexpectedStorage) exactInstant completedParts
      archived <- maybe (reject UnexpectedStorage) exactInstant archivedParts
      unless (maybe True (<= completed) started) (reject UnexpectedStorage)
      identifier <- maybe (reject UnexpectedStorage) pure (mkSessionId (UUID.toText session))
      pure (OriginalDescriptor identifier sequenceNo schema byteLength units digest started completed archived)
    -- Extract individual UTC calendar components as exact numerics. PG's
    -- extract(epoch) rounds microseconds near its extreme finite years, even
    -- though the timestamp stores them. Second-of-minute avoids that loss.
    -- PostgreSQL BC years are negative with no zero; convert to astronomical
    -- Gregorian numbering before constructing the exact UTCTime.
    exactInstant (PGArray [yearField, monthField, dayField, hourField, minuteField, secondField]) = do
      year <- exactInteger yearField
      month <- exactInteger monthField
      day <- exactInteger dayField
      hour <- exactInteger hourField
      minute <- exactInteger minuteField
      let second = toRational secondField
          astronomicalYear = if year < 0 then year + 1 else year
      unless (year /= 0 && month >= 1 && month <= 12 && day >= 1 && day <= 31 && hour >= 0 && hour <= 23 && minute >= 0 && minute <= 59 && second >= 0 && second < 60 && denominator (second * 1000000) == 1) (reject UnexpectedStorage)
      date <- maybe (reject UnexpectedStorage) pure (fromGregorianValid astronomicalYear (fromInteger month) (fromInteger day))
      let at = secondsToDiffTime (hour * 3600 + minute * 60) + fromRational second
      pure (UTCTime date at)
    exactInstant _ = reject UnexpectedStorage
    exactInteger value = do
      let exact = toRational value
      unless (denominator exact == 1) (reject UnexpectedStorage)
      pure (numerator exact)

advance :: OriginalExitClaims -> Int64 -> Int64 -> Maybe OriginalExitPartial -> B.ByteString -> IO OriginalExitClaims
advance claims completed after partial chain =
  maybe (reject UnexpectedStorage) pure $
    mkOriginalExitClaims (exitOwner claims) (exitEpoch claims) (exitHighWater claims) (exitMaximumSequence claims) (exitTotalCount claims) completed after partial chain (exitExpires claims)

freshPage :: OriginalExitLimits -> Connection -> UUID -> OriginalExitClaims -> IO ([OriginalFragment], OriginalExitClaims)
freshPage limits connection owner claims
  | originalExitComplete claims = pure ([], claims)
  | otherwise = do
      headers <- loadHeaders connection owner (exitAfterSequence claims) (exitHighWater claims) (exitFragmentLimit limits + 1)
      case headers of
        [] -> reject UnexpectedStorage -- signed remaining originals, not silently truncated
        first : _ | exitByteLength first > exitRawByteLimit limits -> do
          -- Validate the complete legal original once in bounded SQL chunks
          -- before sending its first fragment. No 6MB Haskell allocation.
          validateLargeOriginal connection owner first
          let lengthToSend = exitRawByteLimit limits
          bytes <- loadFragment connection owner first 0 lengthToSend
          partial <- maybe (reject UnexpectedStorage) pure (mkOriginalExitPartial (exitSequence first) lengthToSend (descriptorLeaf first))
          next <- advance claims (exitCompletedCount claims) (exitAfterSequence claims) (Just partial) (exitChain claims)
          pure ([OriginalFragment first 0 bytes], next)
        _ -> do
          let chosen = fitting (exitRawByteLimit limits) (exitFragmentLimit limits) headers
          fragments <- loadWholeBatch connection owner chosen
          case reverse chosen of
            [] -> reject UnexpectedStorage
            lastItem : _ -> do
              let count = fromIntegral (length chosen)
              when (count > exitTotalCount claims - exitCompletedCount claims) (reject UnexpectedStorage)
              next <- advance claims (exitCompletedCount claims + count) (exitSequence lastItem) Nothing (List.foldl' manifestStep (exitChain claims) chosen)
              pure (fragments, next)
  where
    fitting _ 0 _ = []
    fitting remaining count (item : rest) | exitByteLength item <= remaining = item : fitting (remaining - exitByteLength item) (count - 1) rest
    fitting _ _ _ = []

-- Fetch only selected records with their exact bounded lengths. The SQL
-- substring limit is per descriptor even if a privileged operator changes
-- bytes between queries; the service's legitimate owner lock excludes that.
loadWholeBatch :: Connection -> UUID -> [OriginalDescriptor] -> IO [OriginalFragment]
loadWholeBatch connection owner items = do
  let sequences = map exitSequence items
      lengths = map exitByteLength items
      sessions = map (sessionUUID . exitSession) items
  rows <- query connection "SELECT requested.seq,substring(o.original_utf8 from 1 for requested.byte_length::integer) FROM unnest(?::bigint[],?::bigint[],?::uuid[]) AS requested(seq,byte_length,session_id) JOIN genesis.originals o ON o.owner_id=? AND o.archive_seq=requested.seq AND o.session_id=requested.session_id WHERE octet_length(o.original_utf8)=requested.byte_length AND NOT EXISTS (SELECT 1 FROM genesis.purged_sessions p WHERE p.owner_id=o.owner_id AND p.session_id=o.session_id) ORDER BY requested.seq" (PGArray sequences, PGArray lengths, PGArray sessions, owner) :: IO [(Int64, B.ByteString)]
  unless (map fst rows == sequences) (reject UnexpectedStorage)
  sequence [do validateWhole item bytes; pure (OriginalFragment item 0 bytes) | (item, (_, bytes)) <- zip items rows]

validateWhole :: OriginalDescriptor -> B.ByteString -> IO ()
validateWhole item bytes = do
  decoded <- either (const (reject UnexpectedStorage)) pure (TE.decodeUtf8' bytes)
  original <- either (const (reject UnexpectedStorage)) pure (mkOriginal decoded)
  unless (fromIntegral (B.length bytes) == exitByteLength item && originalBytes original == bytes && utf16Units original == exitUtf16Units item && sha256Bytes bytes == exitOriginalDigest item) (reject UnexpectedStorage)

loadFragment :: Connection -> UUID -> OriginalDescriptor -> Int64 -> Int64 -> IO B.ByteString
loadFragment connection owner item offset lengthToRead = do
  unless (offset >= 0 && lengthToRead > 0 && lengthToRead <= 256 * 1024 && offset < exitByteLength item && lengthToRead <= exitByteLength item - offset) (reject UnexpectedStorage)
  rows <- query connection "SELECT substring(o.original_utf8 from ?::integer for ?::integer) FROM genesis.originals o WHERE o.owner_id=? AND o.archive_seq=? AND o.session_id=? AND octet_length(o.original_utf8)=? AND o.original_sha256=? AND NOT EXISTS (SELECT 1 FROM genesis.purged_sessions p WHERE p.owner_id=o.owner_id AND p.session_id=o.session_id)" (offset + 1, lengthToRead, owner, exitSequence item, sessionUUID (exitSession item), exitByteLength item, Binary (exitOriginalDigest item)) :: IO [Only B.ByteString]
  case rows of
    [Only bytes] | fromIntegral (B.length bytes) == lengthToRead -> pure bytes
    _ -> reject UnexpectedStorage

-- Strict incremental validation with at most three carried UTF-8 bytes.
-- A malformed suffix can be delayed only until the next chunk; nonempty
-- carry at EOF is a failure. SHA and UTF-16 units cover the whole original.
validateLargeOriginal :: Connection -> UUID -> OriginalDescriptor -> IO ()
validateLargeOriginal connection owner item = loop 0 Hash.hashInit B.empty 0
  where
    loop :: Int64 -> Hash.Context Hash.SHA256 -> B.ByteString -> Int -> IO ()
    loop offset digest carry units
      | offset == exitByteLength item = unless (B.null carry && units == exitUtf16Units item && (BA.convert (Hash.hashFinalize digest) :: B.ByteString) == exitOriginalDigest item) (reject UnexpectedStorage)
      | otherwise = do
          let amount = min (256 * 1024) (exitByteLength item - offset)
          bytes <- loadFragment connection owner item offset amount
          (decoded, nextCarry) <- decodePrefix (carry <> bytes)
          let nextUnits = T.foldl' (\n c -> n + if ord c > 0xffff then 2 else 1) units decoded
          when (nextUnits > 2000000) (reject UnexpectedStorage)
          let nextDigest = Hash.hashUpdate digest bytes
          nextDigest `seq` loop (offset + amount) nextDigest nextCarry nextUnits
    decodePrefix bytes = tryTrim 0
      where
        tryTrim trimmed
          | trimmed > min 3 (B.length bytes) = reject UnexpectedStorage
          | otherwise =
              let (prefix, suffix) = B.splitAt (B.length bytes - trimmed) bytes
               in case TE.decodeUtf8' prefix of
                    Right text -> pure (text, suffix)
                    Left _ -> tryTrim (trimmed + 1)

resumeFragment :: OriginalExitLimits -> Connection -> UUID -> OriginalExitClaims -> OriginalExitPartial -> IO ([OriginalFragment], OriginalExitClaims)
resumeFragment limits connection owner claims partial = do
  let sequenceNo = exitPartialSequence partial
      offset = exitPartialOffset partial
  headers <- loadHeaders connection owner (sequenceNo - 1) sequenceNo 1
  item <- case headers of
    [actual] | exitSequence actual == sequenceNo && descriptorLeaf actual == exitPartialLeaf partial -> pure actual
    _ -> reject UnexpectedStorage
  unless (offset > 0 && offset < exitByteLength item) (reject UnexpectedStorage)
  let amount = min (exitRawByteLimit limits) (exitByteLength item - offset)
      nextOffset = offset + amount
  bytes <- loadFragment connection owner item offset amount
  next <-
    if nextOffset == exitByteLength item
      then do
        when (exitCompletedCount claims >= exitTotalCount claims) (reject UnexpectedStorage)
        advance claims (exitCompletedCount claims + 1) sequenceNo Nothing (manifestStep (exitChain claims) item)
      else do
        continued <- maybe (reject UnexpectedStorage) pure (mkOriginalExitPartial sequenceNo nextOffset (descriptorLeaf item))
        advance claims (exitCompletedCount claims) (exitAfterSequence claims) (Just continued) (exitChain claims)
  pure ([OriginalFragment item offset bytes], next)
