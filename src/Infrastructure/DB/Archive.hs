{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE DeriveDataTypeable #-}
module Infrastructure.DB.Archive (ArchiveResult(..), archiveSession, loadOriginal, pullWindow) where
import Core.Types
import Core.Error
import Modules.Writing.Domain
import Modules.Sync.Domain
import Control.Exception (Exception, throwIO, try)
import Control.Monad (unless, when)
import Data.Aeson (encode)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Int (Int64)
import Data.Time (UTCTime)
import Data.UUID (UUID)
import qualified Data.UUID as UUID
import Database.PostgreSQL.Simple

data Rejected=Rejected DomainError deriving (Show)
instance Exception Rejected
reject :: DomainError -> IO a
reject=throwIO . Rejected
asResult :: IO a -> IO (Either DomainError a)
asResult act=do r<-try act; pure $ case r of Left (Rejected e)->Left e; Right a->Right a

data ArchiveResult=ArchiveResult { createdNew :: Bool, archiveReceipt :: ArchiveReceipt } deriving (Eq,Show)
ownerContext :: Connection -> AccountContext -> IO UUID
ownerContext c ctx=do
 let owner=accountUUID(accountId ctx)
 _ <- query c "SELECT set_config('app.owner_id', ?, true)" (Only(UUID.toText owner)) :: IO [Only T.Text]
 pure owner
assertActiveEntitlement :: Connection -> UUID -> IO Int64
assertActiveEntitlement c owner=do
 rows<-query c "SELECT sync_seq,state FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only owner)::IO [(Int64,T.Text)]
 n<-case rows of [(seqNo,"active")]->pure seqNo; _->reject AccountUnavailable
 ent<-query c "SELECT EXISTS(SELECT 1 FROM genesis.entitlements WHERE owner_id=? AND entitlement='cloud_sync' AND valid_until>now())" (Only owner)::IO [Only Bool]
 unless (ent==[Only True]) (reject CloudNotEntitled)
 pure n
-- The context is a verified principal supplied by the future Identity module;
-- only the isolated test calls the constructor directly. No HTTP access yet.
archiveSession :: Connection -> AccountContext -> AccountId -> ArchiveRequest -> IO (Either DomainError ArchiveResult)
archiveSession c ctx expected request
 | accountId ctx/=expected = pure(Left WrongAccount)
 | otherwise=asResult $ withTransaction c $ do
   r<-either reject pure(validateRequest request)
   owner<-ownerContext c ctx
   n<-assertActiveEntitlement c owner
   let sid=sessionUUID(arSession r); op=operationUUID(arOperation r); orig=arOriginal r; digest=requestFingerprint r
   tomb<-query c "SELECT EXISTS(SELECT 1 FROM genesis.purged_sessions WHERE owner_id=? AND session_id=?) OR EXISTS(SELECT 1 FROM genesis.purged_operations WHERE owner_id=? AND operation_id=?)" (owner,sid,owner,op)::IO [Only Bool]
   when (tomb==[Only True]) (reject SessionPurged)
   st<-query c "SELECT trashed_at FROM genesis.session_state WHERE owner_id=? AND session_id=?" (owner,sid)::IO [Only(Maybe UTCTime)]
   case st of [Only(Just _)]->reject SessionTrashed; _->pure ()
   rec<-query c "SELECT session_id,request_sha256,change_seq,kind FROM genesis.operation_receipts WHERE owner_id=? AND operation_id=?" (owner,op)::IO [(UUID,Binary B.ByteString,Int64,T.Text)]
   stored<-query c "SELECT original_utf8,started_at,completed_at,schema_version FROM genesis.originals WHERE owner_id=? AND session_id=?" (owner,sid)::IO [(Binary B.ByteString,Maybe UTCTime,UTCTime,Int)]
   let exact=case stored of [(Binary b,start,end,1)]->b==originalBytes orig&&start==arStarted r&&end==arCompleted r; _->False
       makeReceipt seqNo=ArchiveReceipt expected (arSession r) (arOperation r) (originalDigest orig) (arCompleted r) seqNo
       saveReceipt seqNo=do
         let receipt=makeReceipt seqNo; json=TE.decodeUtf8(L.toStrict(encode(receiptValue receipt)))
         _<-execute c "INSERT INTO genesis.operation_receipts(owner_id,operation_id,kind,session_id,request_sha256,change_seq,receipt) VALUES(?,?,'archive',?,?,?,?::jsonb)" (owner,op,sid,Binary digest,seqNo,json)
         pure receipt
   case rec of
    [(recSid,Binary recHash,seqNo,"archive")] | recSid==sid && recHash==digest && exact->pure(ArchiveResult False(makeReceipt seqNo))
    []->case stored of
      [_] | exact->do
        seqs<-query c "SELECT seq FROM genesis.changes WHERE owner_id=? AND session_id=? AND kind='archived'" (owner,sid)::IO [Only Int64]
        case seqs of [Only seqNo]->ArchiveResult False <$> saveReceipt seqNo; _->reject UnexpectedStorage
      []->do
        when (n==maxBound) (reject UnexpectedStorage)
        let seqNo=n+1
        _<-execute c "INSERT INTO genesis.originals(owner_id,session_id,schema_version,started_at,completed_at,original_utf8,utf16_units) VALUES(?,?,1,?,?,?,?)" (owner,sid,arStarted r,arCompleted r,Binary(originalBytes orig),utf16Units orig)
        _<-execute c "INSERT INTO genesis.session_state(owner_id,session_id,revision) VALUES(?,?,1)" (owner,sid)
        _<-execute c "INSERT INTO genesis.search_projection(owner_id,session_id,projection_version,text_for_search) VALUES(?,?,1,?)" (owner,sid,searchProjection orig)
        _<-execute c "UPDATE genesis.accounts SET sync_seq=? WHERE owner_id=?" (seqNo,owner)
        _<-execute c "INSERT INTO genesis.changes(owner_id,seq,kind,session_id,resource_revision) VALUES(?,?,'archived',?,1)" (owner,seqNo,sid)
        ArchiveResult True <$> saveReceipt seqNo
      _->reject OperationConflict
    _->reject OperationConflict

loadOriginal :: Connection -> AccountContext -> AccountId -> SessionId -> IO (Either DomainError (Maybe B.ByteString))
loadOriginal c ctx expected sid
 | accountId ctx/=expected=pure(Left WrongAccount)
 | otherwise=asResult $ withTransaction c $ do
  owner<-ownerContext c ctx
  _<-assertActiveEntitlement c owner
  rows<-query c "SELECT original_utf8 FROM genesis.originals WHERE owner_id=? AND session_id=?" (owner,sessionUUID sid)::IO [Only(Binary B.ByteString)]
  case rows of []->pure Nothing; [Only(Binary b)]->pure(Just b); _->reject UnexpectedStorage

-- Internal page; wire opaque cursor and epoch/HMAC validation remain a later gate.
pullWindow :: Connection -> AccountContext -> AccountId -> Int64 -> Maybe Int64 -> Int -> IO (Either DomainError Window)
pullWindow c ctx expected after frozenHigh limit
 | accountId ctx/=expected=pure(Left WrongAccount)
 | after<0 || limit<1 || limit>500 =pure(Left InvalidJson)
 | otherwise=asResult $ withTransaction c $ do
  owner<-ownerContext c ctx
  current<-assertActiveEntitlement c owner
  let h=maybe current id frozenHigh
  when (h<after||h>current) (reject InvalidJson)
  rows<-query c "SELECT seq,session_id FROM genesis.changes WHERE owner_id=? AND seq>? AND seq<=? ORDER BY seq LIMIT ?" (owner,after,h,limit)::IO [(Int64,UUID)]
  cs<-traverse (\(n,sid)->case mkSessionId(UUID.toText sid) of Just s->pure(Change n s); Nothing->reject UnexpectedStorage) rows
  let pos=foldl(\_ x->sequenceNumber x) after cs; w=Window after h cs (pos<h)
  unless(validateWindow w)(reject UnexpectedStorage)
  pure w
