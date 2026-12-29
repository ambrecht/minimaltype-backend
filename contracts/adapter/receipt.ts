/** Pure contract probe. No network, persistence, WRITE/store mutation or production integration. */
export type CloudMapping={accountId:string;archiveLineageId:string;localId:number;cloudId:string}
export type ArchiveRequest={sessionId:string;operationId:string;schemaVersion:1;text:string;startedAt:string|null;completedAt:string}
export type ArchiveReceipt={accountId:string;sessionId:string;operationId:string;schemaVersion:1;textSha256:string;completedAt:string;originalRevision:'1';changeSequence:string;result:'archived'}
export type CloudSession={accountId:string;sessionId:string;schemaVersion:1;text:string;textSha256:string;startedAt:string|null;completedAt:string;archivedAt:string;lifecycleRevision:string;trashedAt:string|null;metadata:{title:string|null;tags:string[];status:'draft'|'in_progress'|'revised'|'final'}}
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
const utc=/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/
export function validOriginal(text:string){
 if(typeof text!=='string'||text.length===0||text.length>2_000_000) return false
 for(let i=0;i<text.length;i++){
  const c=text.charCodeAt(i)
  if(c>=0xd800&&c<=0xdbff){const n=text.charCodeAt(++i);if(!(n>=0xdc00&&n<=0xdfff))return false}
  else if(c>=0xdc00&&c<=0xdfff)return false
 }
 return new TextEncoder().encode(text).length<=6_000_000
}
async function hash(text:string){return [...new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(text)))].map(x=>x.toString(16).padStart(2,'0')).join('')}
const instant=(x:string)=>utc.test(x)&&Number.isFinite(Date.parse(x))&&new Date(x).toISOString()===x
function validMapping(m:CloudMapping){return [m.accountId,m.archiveLineageId,m.cloudId].every(x=>uuid.test(x))&&Number.isSafeInteger(m.localId)&&m.localId>0}
/** Caller must enforce these constraints atomically within a durable IndexedDB transaction. */
export function checkMapping(existing:CloudMapping[],candidate:CloudMapping){
 if(!validMapping(candidate))throw Error('invalid_mapping')
 for(const row of existing){
  if(row.accountId!==candidate.accountId)continue
  const sameLocal=row.archiveLineageId===candidate.archiveLineageId&&row.localId===candidate.localId
  const sameCloud=row.cloudId===candidate.cloudId
  if(sameLocal!==sameCloud)throw Error('mapping_conflict')
 }
 return candidate
}
export async function adaptVerifiedArchive(accountId:string,mapping:CloudMapping,pending:ArchiveRequest,receipt:ArchiveReceipt,original:CloudSession){
 if(!validMapping(mapping)||mapping.accountId!==accountId||mapping.cloudId!==pending.sessionId||!uuid.test(pending.sessionId)||!uuid.test(pending.operationId)||pending.schemaVersion!==1||!instant(pending.completedAt)||pending.startedAt!==null&&(!instant(pending.startedAt)||pending.startedAt>pending.completedAt)||!validOriginal(pending.text))throw Error('invalid_local_operation')
 const digest=await hash(pending.text)
 if(receipt.accountId!==accountId||receipt.sessionId!==pending.sessionId||receipt.operationId!==pending.operationId||receipt.schemaVersion!==1||receipt.originalRevision!=='1'||receipt.result!=='archived'||receipt.completedAt!==pending.completedAt||receipt.textSha256!==digest||!(/^[1-9][0-9]{0,18}$/.test(receipt.changeSequence))||BigInt(receipt.changeSequence)>9223372036854775807n)throw Error('receipt_mismatch')
 if(original.accountId!==accountId||original.sessionId!==pending.sessionId||original.schemaVersion!==1||original.text!==pending.text||original.textSha256!==digest||original.completedAt!==pending.completedAt||original.startedAt!==pending.startedAt||original.trashedAt!==null)throw Error('original_mismatch')
 // This is a local adapter view, NOT permission to retire an existing local pending session or to write cloud records.
 return {success:true as const,data:{id:mapping.localId,text:original.text,archive_operation_id:pending.operationId,created_at:original.completedAt,word_count:original.text.trim()?original.text.trim().split(/\s+/).length:0,char_count:original.text.length,letter_count:Array.from(original.text.replace(/\s/g,'')).length,title:original.metadata.title,tags:original.metadata.tags,status:original.metadata.status}}
}
