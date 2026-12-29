/** P0 pure check; durable cursor writes must occur atomically with resource writes. */
export type Change={sequence:string;kind:string;sessionId:string;revisionId:string|null;resourceRevision:string}
export type SyncPage={accountId:string;epoch:string;highWater:string;afterSequence:string;nextCursor:string;hasMore:boolean;changes:Change[]}
export type AppliedCursor={accountId:string;epoch:string;sequence:string;cursor:string|null;windowHighWater?:string}
const decimal=(v:string)=>{if(!/^(0|[1-9][0-9]{0,18})$/.test(v))throw Error('invalid_sequence');const n=BigInt(v);if(n>9223372036854775807n)throw Error('invalid_sequence');return n}
export async function applyPage(current:AppliedCursor,page:SyncPage,atomicApply:(changes:Change[],next:AppliedCursor)=>Promise<void>):Promise<AppliedCursor>{
 if(page.accountId!==current.accountId||page.epoch!==current.epoch||page.afterSequence!==current.sequence||!page.nextCursor||page.changes.length>500)throw Error('sync_context_mismatch')
 if(current.windowHighWater&&current.windowHighWater!==page.highWater)throw Error('sync_window_mismatch')
 let sequence=decimal(current.sequence);const high=decimal(page.highWater)
 if(high<sequence)throw Error('receding_highwater')
 for(const c of page.changes){const n=decimal(c.sequence);if(n!==sequence+1n||n>high)throw Error('sync_gap_or_duplicate');sequence=n}
 if(page.hasMore!==(sequence<high)||page.hasMore&&page.changes.length===0)throw Error('sync_incomplete_page')
 const next:AppliedCursor={accountId:current.accountId,epoch:current.epoch,sequence:String(sequence),cursor:page.nextCursor,...(page.hasMore?{windowHighWater:page.highWater}:{})}
 // The callback must fetch & validate immutable resources first, then persist all records and cursor together. If it rejects, caller retains old cursor.
 await atomicApply(page.changes,next)
 return next
}
