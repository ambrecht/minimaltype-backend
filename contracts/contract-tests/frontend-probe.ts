import assert from 'node:assert/strict'
import {applyPage,type SyncPage,type AppliedCursor} from '../adapter/sync'
import pageJson from '../fixtures/sync-page.json'
import {adaptVerifiedArchive,validOriginal,checkMapping,type ArchiveRequest,type ArchiveReceipt,type CloudSession} from '../adapter/receipt'
import requestJson from '../fixtures/archive-request.json'
import receiptJson from '../fixtures/archive-receipt.json'
import originalJson from '../fixtures/session.json'
import map from '../fixtures/mapping.json'
import {assertSavedSessionResponse} from '@minimaltype-front/features/write/lib/typewriter-client'
import {normalizeArchiveSessionDto} from '@minimaltype-front/features/sessions/adapters'
import {refineDocumentSchema} from '@minimaltype-front/features/refine/types'
const request=requestJson as ArchiveRequest, receipt=receiptJson as ArchiveReceipt, original=originalJson as CloudSession
async function main(){
 const adapted=await adaptVerifiedArchive(map.accountId,map,request,receipt,original)
 assert.equal(assertSavedSessionResponse(adapted,request.text,request.operationId).id,42)
 const view=normalizeArchiveSessionDto(adapted.data);assert.equal(view.id,42);assert.equal(view.text,request.text);assert.equal(view.full_text_loaded,true)
 console.log('PASS actual frontend receipt and archive DTO, exact NUL/CRLF/decomposed/Unicode/whitespace')
 const doc=refineDocumentSchema.parse({id:93,root_session_id:42,working_draft_text:null,working_draft_updated_at:null,created_at:original.completedAt,original:{id:42,title:null,text:original.text,created_at:original.completedAt}});assert.equal(doc.original?.text,request.text)
 console.log('PASS numeric local REFINE contract with separate cloud identity')
 for(const [label,p,r,o] of [
  ['wrong receipt account',request,{...receipt,accountId:'00000000-0000-0000-0000-000000000001'},original],
  ['wrong detail account',request,receipt,{...original,accountId:'00000000-0000-0000-0000-000000000001'}],
  ['wrong operation',request,{...receipt,operationId:'00000000-0000-0000-0000-000000000001'},original],
  ['wrong hash',request,{...receipt,textSha256:'0'.repeat(64)},original],
  ['wrong original',request,receipt,{...original,text:original.text.trim()}],
  ['trashed original',request,receipt,{...original,trashedAt:original.completedAt}],
  ['invalid unicode',{...request,text:'\ud800'},receipt,original]
 ] as const){await assert.rejects(adaptVerifiedArchive(map.accountId,map,p,r,o));console.log('PASS reject '+label)}
 await assert.rejects(adaptVerifiedArchive('00000000-0000-0000-0000-000000000001',map,request,receipt,original));console.log('PASS reject wrong account')
 assert.equal(checkMapping([map],map),map);assert.throws(()=>checkMapping([map],{...map,cloudId:'00000000-0000-0000-0000-000000000001'}));assert.throws(()=>checkMapping([map],{...map,localId:43}));console.log('PASS owner-scoped mapping collision guards')
 assert.equal(validOriginal('🪶'.repeat(300000)),true);assert.equal(validOriginal('界'.repeat(2000000)),true);assert.equal(validOriginal('界'.repeat(2000001)),false);assert.equal(validOriginal('\ud800'),false);assert.equal(validOriginal('\udc00'),false);assert.equal(validOriginal('  \r\n\0'),true);console.log('PASS shared limits and lossless text-validation boundaries')
 const page=pageJson as SyncPage, base:AppliedCursor={accountId:page.accountId,epoch:page.epoch,sequence:'1841',cursor:null}
 let commits=0; const advanced=await applyPage(base,page,async(changes,next)=>{assert.equal(changes.length,1);assert.equal(next.sequence,'1842');commits++})
 assert.equal(advanced.cursor,page.nextCursor);assert.equal(base.sequence,'1841');assert.equal(commits,1)
 await assert.rejects(applyPage(base,{...page,highWater:'1843',changes:[{...page.changes[0],sequence:'1843'}]},async()=>{throw Error('must not commit')}),/sync_gap_or_duplicate/)
 await assert.rejects(applyPage(base,{...page,epoch:'00000000-0000-0000-0000-000000000001'},async()=>{throw Error('must not commit')}),/sync_context_mismatch/)
 await assert.rejects(applyPage(base,page,async()=>{throw Error('durability failure')}),/durability failure/);assert.equal(base.sequence,'1841')
 console.log('PASS delta sequence/epoch/gap/durable-callback gating (in-memory, not IndexedDB)')
}
main().catch(e=>{console.error(e);process.exitCode=1})
