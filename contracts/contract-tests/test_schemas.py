import json, pathlib, unittest
from jsonschema import Draft202012Validator, FormatChecker
from referencing import Registry, Resource
root=pathlib.Path(__file__).resolve().parents[1]
all_schemas={p.stem:json.loads(p.read_text()) for p in (root/'schemas').glob('*.json')}
reg=Registry().with_resources((s['$id'],Resource.from_contents(s)) for s in all_schemas.values())
def load(name):return json.loads((root/'fixtures'/f'{name}.json').read_text())
def validator(name):return Draft202012Validator(all_schemas[name],registry=reg,format_checker=FormatChecker())
class Contract(unittest.TestCase):
 def test_valid_schemas(self):
  for name,s in all_schemas.items():
   with self.subTest(name=name): Draft202012Validator.check_schema(s)
 def test_valid_fixtures(self):
  for name in ['archive-request','archive-receipt','session','sync-page']:
   with self.subTest(name=name): validator(name).validate(load(name))
 def test_old_proposal_receipt_is_rejected(self):
  self.assertFalse(validator('archive-receipt').is_valid({'sessionId':load('session')['sessionId'],'status':'archived','revision':'1','cursor':'1842'}))
 def test_original_not_text_rejected(self):
  x=load('archive-request');x['original']=x.pop('text');self.assertFalse(validator('archive-request').is_valid(x))
 def test_owner_injection_rejected(self):
  x=load('archive-request');x['ownerId']=load('mapping')['accountId'];self.assertFalse(validator('archive-request').is_valid(x))
 def test_numeric_id_rejected_at_cloud_boundary(self):
  x=load('archive-request');x['sessionId']=42;self.assertFalse(validator('archive-request').is_valid(x))
 def test_empty_original_rejected(self):
  x=load('archive-request');x['text']='';self.assertFalse(validator('archive-request').is_valid(x))
 def test_lost_timestamp_allowed_for_import(self):
  x=load('archive-request');self.assertIsNone(x['startedAt']);self.assertTrue(validator('archive-request').is_valid(x))
 def test_openapi_refs_exist(self):
  api=json.loads((root/'openapi.yaml').read_text());ids=[]
  def walk(x):
   if isinstance(x,dict):
    if '$ref' in x:self.assertTrue((root/x['$ref']).exists(),x['$ref'])
    if 'operationId' in x:ids.append(x['operationId'])
    for value in x.values():walk(value)
   elif isinstance(x,list):
    for value in x:walk(value)
  walk(api);self.assertEqual(len(ids),len(set(ids)))
if __name__=='__main__':unittest.main(verbosity=2)
