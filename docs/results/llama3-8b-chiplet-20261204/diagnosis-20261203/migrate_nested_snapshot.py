"""Reuse old legal groups only for an exactly checked insertion of FIFO PMUs.
The compiler's unchanged snapshot loader still validates every resulting group.
"""
from pathlib import Path
import json,re,hashlib,sys

def field(s,name):
 m=re.search(r'\b'+name+r': (\[[^\]]*\]|ChannelID \{ id: \d+ \})',s);assert m,(name,s[:100]);return list(map(int,re.findall(r'ChannelID \{ id: (\d+) \}',m[1])))
def migrate(old,new):
 assert old['source_pb_sha256']==new['source_pb_sha256']
 a=old['identity'];b=new['identity'];count=len(a['nodes']);assert len(b['nodes'])>count
 for key in a:
  if key=='nodes':continue
  assert a[key]==(b[key][:count] if key=='phase' else b[key]),('identity changed',key)
 rewires={};inserted=[]
 for i,s in enumerate(b['nodes'][count:],count):
  assert s.startswith('Bufferize {') and 'passthrough: true' in s
  inputs=field(s,'data_inputs');outputs=field(s,'data_outputs');tokens=field(s,'token_outputs');requests=field(s,'token_requests')
  assert len(inputs)==len(outputs)==len(tokens)==1 and tokens==requests
  cap=int(re.search(r'storage_limit: Some\((\d+)\)',s)[1]);assert cap&0x80000000 and 0<(cap&0x7fffffff)<=1024
  assert inputs[0] not in rewires;rewires[inputs[0]]=outputs[0];inserted.append(i)
 changed=[];used=set()
 for i,(x,y) in enumerate(zip(a['nodes'],b['nodes'])):
  if x==y:continue
  assert x.startswith('StepParallelize {') and y.startswith('StepParallelize {'),i
  old_out=field(x,'outputs');new_out=field(y,'outputs');assert len(old_out)==len(new_out)
  normalized=y
  for before,after in zip(old_out,new_out):
   if before==after:continue
   assert rewires.get(after)==before,(i,before,after);used.add(after)
   normalized=normalized.replace('ChannelID { id: %d }'%after,'ChannelID { id: %d }'%before)
  assert normalized==x,('other operator fields changed',i);changed.append(i)
 assert used==set(rewires),'every new buffer must match exactly checked partition output'
 # Recreate only multi-node groups containing a rewired partition. This avoids
 # retaining a group whose old internal edge now traverses an external PMU.
 affected=set();kept=[]
 for group in old['groups']:
  if len(group['nodes'])>1 and set(group['nodes']).intersection(changed):affected.update(group['nodes'])
  else:kept.append(group)
 affected.update(inserted);replacement=[]
 for group in new['groups']:
  ids=set(group['nodes'])
  if ids&affected:assert ids<=affected,('replacement crosses affected group',group);replacement.append(group)
 groups=kept+replacement;assert sorted(i for g in groups for i in g['nodes'])==list(range(len(b['nodes'])))
 result=dict(new,groups=groups,score={'requires_compiler_revalidation':True},migration={'old_groups':len(old['groups']),'kept_groups':len(kept),'replacement_groups':len(replacement),'rewired_nodes':changed,'inserted_nodes':inserted,'no_identity_guard_bypass':True})
 return result
if __name__=='__main__':
 old,new,out=map(Path,sys.argv[1:]);r=migrate(json.loads(old.read_text()),json.loads(new.read_text()));r['migration'].update(old_snapshot_sha256=hashlib.sha256(old.read_bytes()).hexdigest(),new_identity_snapshot_sha256=hashlib.sha256(new.read_bytes()).hexdigest());out.write_text(json.dumps(r));out.with_suffix('.proof.json').write_text(json.dumps(r['migration'],indent=2));print(r['migration'])
