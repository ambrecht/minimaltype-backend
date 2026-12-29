import json, pathlib
R=pathlib.Path(__file__).parent
U={'type':'string','format':'uuid','pattern':'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'}
T={'type':'string','format':'date-time','pattern':r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$'}
D={'type':'string','pattern':'^(0|[1-9][0-9]{0,18})$'}
H={'type':'string','pattern':'^[0-9a-f]{64}$'}
C={'type':'string','minLength':1,'maxLength':2048}
TEXT={'type':'string','maxLength':2000000,'description':'Unicode scalar sequence; <=2,000,000 UTF-16 code units and <=6,000,000 UTF-8 bytes; no normalization. Runtime limits in addition to JSON Schema.'}
ORIG={**TEXT,'minLength':1}
META={'type':'object','additionalProperties':False,'properties':{'title':{'type':['string','null'],'maxLength':1000},'tags':{'type':'array','maxItems':100,'items':{'type':'string','maxLength':256}},'status':{'enum':['draft','in_progress','revised','final']}},'required':['title','tags','status']}
def obj(props, req=None):return {'type':'object','additionalProperties':False,'properties':props,'required':list(props) if req is None else req}
def ref(n):return {'$ref':f'./{n}.json'}
S={}
S['archive-request']=obj({'sessionId':U,'operationId':U,'schemaVersion':{'const':1},'text':ORIG,'startedAt':{'anyOf':[T,{'type':'null'}]},'completedAt':T})
S['archive-receipt']=obj({'accountId':U,'sessionId':U,'operationId':U,'schemaVersion':{'const':1},'textSha256':H,'completedAt':T,'originalRevision':{'const':'1'},'changeSequence':D,'result':{'const':'archived'}})
S['session']=obj({'accountId':U,'sessionId':U,'schemaVersion':{'const':1},'text':ORIG,'textSha256':H,'startedAt':{'anyOf':[T,{'type':'null'}]},'completedAt':T,'archivedAt':T,'lifecycleRevision':D,'trashedAt':{'anyOf':[T,{'type':'null'}]},'metadata':META})
S['change']=obj({'sequence':D,'kind':{'enum':['archived','metadata','trashed','restored','refined','purged','linked']},'sessionId':U,'revisionId':{'anyOf':[U,{'type':'null'}]},'resourceRevision':D})
S['sync-page']=obj({'accountId':U,'epoch':U,'highWater':D,'afterSequence':D,'nextCursor':C,'hasMore':{'type':'boolean'},'changes':{'type':'array','maxItems':500,'items':ref('change')}})
S['snapshot-page']=obj({'accountId':U,'epoch':U,'highWater':D,'snapshotId':U,'nextPage':{'anyOf':[C,{'type':'null'}]},'resumeCursor':{'anyOf':[C,{'type':'null'}]},'sessions':{'type':'array','maxItems':100,'items':ref('session')}})
S['session-page']=obj({'sessions':{'type':'array','maxItems':100,'items':ref('session')},'nextPage':{'anyOf':[C,{'type':'null'}]},'total':{'type':'integer','minimum':0,'maximum':9007199254740991}})
S['metadata-update']=obj({'operationId':U,'expectedRevision':D,'metadata':META})
S['lifecycle-operation']=obj({'operationId':U,'expectedRevision':D})
S['lifecycle-receipt']=obj({'accountId':U,'operationId':U,'sessionId':U,'lifecycleRevision':D,'changeSequence':D,'state':{'enum':['active','trashed','purged']}})
S['refine-create']=obj({'operationId':U,'revisionId':U,'parentRevisionId':{'anyOf':[U,{'type':'null'}]},'text':TEXT,'createdAt':T})
S['refine-revision']=obj({'accountId':U,'sessionId':U,'revisionId':U,'parentRevisionId':{'anyOf':[U,{'type':'null'}]},'text':TEXT,'textSha256':H,'createdAt':T})
S['refine-page']=obj({'revisions':{'type':'array','maxItems':100,'items':ref('refine-revision')},'nextPage':{'anyOf':[C,{'type':'null'}]}})
S['error']=obj({'error':{'enum':['unauthenticated','forbidden','not_found','validation_error','invalid_unicode','text_too_large','operation_conflict','revision_conflict','session_purged','session_trashed','cursor_expired','rate_limited','cloud_not_entitled','temporarily_unavailable']},'requestId':{'type':'string','minLength':1,'maxLength':128},'retryable':{'type':'boolean'}})
S['account']=obj({'accountId':U,'entitlements':{'type':'array','uniqueItems':True,'items':{'enum':['cloud_sync','live_publish']}},'sessionExpiresAt':T})
S['login-request']=obj({'email':{'type':'string','format':'email','maxLength':254}})
S['login-redeem']=obj({'token':{'type':'string','minLength':43,'maxLength':128,'pattern':'^[A-Za-z0-9_-]+$'}})
S['login-token']=obj({'accessToken':{'type':'string','minLength':64,'maxLength':256,'pattern':'^[A-Za-z0-9._-]+$'},'expiresAt':T,'accountId':U})
S['live-start']=obj({'operationId':U,'broadcastId':U,'visibility':{'enum':['unlisted','public']}})
S['live-event']=obj({'operationId':U,'eventId':U,'text':{**ORIG,'maxLength':5000}})
S['live-receipt']=obj({'broadcastId':U,'eventId':{'anyOf':[U,{'type':'null'}]},'sequence':D,'state':{'enum':['active','ended']}})
for name,schema in S.items():
 p=R/'schemas'/f'{name}.json';p.write_text(json.dumps({'$schema':'https://json-schema.org/draft/2020-12/schema','$id':f'https://minimaltype.invalid/contracts/1/schemas/{name}.json',**schema},ensure_ascii=False,indent=2)+'\n')
# OpenAPI 3.1 accepts JSON syntax as YAML. No generated SDK until both teams approve.
def api_ref(n):return {'$ref':f'./schemas/{n}.json'}
def resp(n,desc='Success'):return {'description':desc,'content':{'application/json':{'schema':api_ref(n)}}}
def req(n):return {'required':True,'content':{'application/json':{'schema':api_ref(n)}}}
def param(n,s,in_='query',required=False):return {'name':n,'in':in_,'required':required,'schema':s}
ID=param('sessionId',U,'path',True); BID=param('broadcastId',U,'path',True)
P=param('page',C); LIMIT=param('limit',{'type':'integer','minimum':1,'maximum':100}); OP=param('Idempotency-Key',U,'header',True)
E={str(c):resp('error',d) for c,d in [(400,'Invalid request'),(401,'Unauthenticated'),(403,'Forbidden'),(404,'Not found'),(409,'Conflict'),(410,'Purged or cursor expired'),(413,'Too large'),(429,'Rate limited'),(503,'Temporarily unavailable')]}
def operation(id, code, schema=None, body=None, params=None, stage='P0', extra=None,security=None):
 r={str(code):resp(schema) if schema else {'description':'Success'},**E};r.update(extra or {})
 o={'operationId':id,'x-stage':stage,'responses':r}
 if body:o['requestBody']=req(body)
 if params:o['parameters']=params
 if security is not None:o['security']=security
 return o
paths={
 '/sessions':{'post':operation('archiveSession',201,'archive-receipt','archive-request',[OP],extra={'200':resp('archive-receipt','Idempotent replay or existing UUID with exact immutable fields')}),'get':operation('history',200,'session-page',params=[P,LIMIT],stage='P1')},
 '/sessions/{sessionId}':{'get':operation('readOriginal',200,'session',params=[ID]),'patch':operation('updateMetadata',200,'session','metadata-update',[ID,OP],stage='P1')},
 '/sessions/search':{'get':operation('search',200,'session-page',params=[param('q',{'type':'string','maxLength':1000},required=True),P,LIMIT],stage='P1')},
 '/sessions/rediscover':{'get':operation('rediscover',200,'session',stage='P1',extra={'204':{'description':'No eligible original'}})},
 '/sessions/trash':{'get':operation('trashList',200,'session-page',params=[P,LIMIT],stage='P1')},
 '/sessions/{sessionId}/trash':{'post':operation('trash',200,'lifecycle-receipt','lifecycle-operation',[ID,OP],stage='P1')},
 '/sessions/{sessionId}/restore':{'post':operation('restore',200,'lifecycle-receipt','lifecycle-operation',[ID,OP],stage='P1')},
 '/sessions/{sessionId}/purge':{'post':operation('purge',200,'lifecycle-receipt','lifecycle-operation',[ID,OP],stage='P1-release-gated')},
 '/sessions/{sessionId}/revisions':{'post':operation('createRefineRevision',201,'refine-revision','refine-create',[ID,OP],stage='P1',extra={'200':resp('refine-revision','Exact replay')}),'get':operation('listRefineRevisions',200,'refine-page',params=[ID,P,LIMIT],stage='P1')},
 '/sync/pull':{'get':operation('pullChanges',200,'sync-page',params=[param('cursor',C),param('limit',{'type':'integer','minimum':1,'maximum':500})])},
 '/sync/snapshot':{'get':operation('snapshot',200,'snapshot-page',params=[P],stage='P0-recovery')},
 '/account':{'get':operation('getAccount',200,'account'),'delete':operation('deleteAccount',204,params=[OP],stage='P1-release-gated')},
 '/auth/login/request':{'post':operation('requestMagicLink',202,body='login-request',security=[])},
 '/auth/login/redeem':{'post':operation('redeemMagicLink',200,'login-token','login-redeem',security=[])},
 '/auth/logout':{'post':operation('logout',204)},
 '/export':{'get':operation('exportArchive',200,stage='P1',extra={'200':{'description':'Versioned NDJSON stream with manifest, exact originals/revisions/metadata and final verification record; see docs.','content':{'application/x-ndjson':{'schema':{'type':'string'}}}}})},
 '/live/broadcasts':{'post':operation('startLive',201,'live-receipt','live-start',[OP],stage='P2')},
 '/live/{broadcastId}/events':{'post':operation('publishConfirmedLine',201,'live-receipt','live-event',[BID,OP],stage='P2')},
 '/live/{broadcastId}/stop':{'post':operation('stopLive',200,'live-receipt',params=[BID,OP],stage='P2')},
 '/live/{broadcastId}/stream':{'get':operation('readLiveStream',200,params=[BID,param('Last-Event-ID',D,'header')],stage='P2',security=[],extra={'200':{'description':'SSE events with monotonically ordered id and JSON data; unlisted access via explicit viewer authorization, public via visibility policy.','content':{'text/event-stream':{'schema':{'type':'string'}}}}})},
 '/billing/webhook':{'post':operation('billingWebhook',204,stage='P2',security=[],params=[param('Stripe-Signature',{'type':'string'},'header',True)])}
}
# Account precondition is not authentication: mismatch must fail before reading/writing private data.
for path,methods in paths.items():
 for method,op in methods.items():
  if op.get('security')==[] or (path=='/account' and method=='get'): continue
  op.setdefault('parameters',[]).append(param('X-Expected-Account',U,'header',True))
paths['/live/{broadcastId}/stream']['get']['security']=[{}, {'viewerCapability':[]}, {'opaqueSession':[]}]
O={'openapi':'3.1.0','info':{'title':'minimalType Genesis Cloud Contract','version':'1.0.0-review.1','description':'Proposal for joint review. P0 is archive and sync vertical slice; all other staged endpoints are not implemented. Separate Cloud Adapter; never a WRITE dependency.'},'servers':[{'url':'/api/v1'}],'security':[{'opaqueSession':[]}],'components':{'securitySchemes':{'opaqueSession':{'type':'http','scheme':'bearer','bearerFormat':'opaque session'},'viewerCapability':{'type':'http','scheme':'bearer','bearerFormat':'scoped live viewer capability'}}},'paths':paths}
(R/'openapi.yaml').write_text(json.dumps(O,ensure_ascii=False,indent=2)+'\n')
