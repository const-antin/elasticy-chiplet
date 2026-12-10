import argparse,json,re,gzip,base64
from audit_broadcast_routes import audit
from pathlib import Path
parser=argparse.ArgumentParser(description='Build the navigable map from actual native placements and targets.')
parser.add_argument('--out',type=Path,required=True)
parser.add_argument('--output',type=Path,required=True)
a=parser.parse_args();p=a.out/'compiler'
r=json.loads((p/'spatial-attention-routes.json').read_text()); pack=json.loads((p/'packing-final-details.json').read_text())
manifest=json.loads((a.out/'step/gpt_oss_layer_manifest.json').read_text())
fp=manifest['flashdecode']['phase_groups']
phases=['QKV projection','Local FlashDecode',*[f'Attention merge {i+1}' for i in range(len(fp['merge_levels']))],'Attention normalize','Output projection + router','Expert FFN + mixture','Residual']
phase={};owners={}
for i,f in enumerate(json.loads((p/'placement_phases.json').read_text())):
 for g in json.loads((p/f).read_text())['final']['groups']:
  phase.setdefault(g['global_id'],[]).append(i); owners[g['global_id']]=g['owner']
ops=[];oi={}; groups=[]
for g in pack:
 gid=g['group'];native=r['native_configs'][str(gid)]; nodes=[]
 for n in g['nodes']:
  s=n['operator'];kind=s.split(' {')[0]
  if kind not in oi: oi[kind]=len(ops);ops.append(kind)
  detail=s.split(', meta:')[0]
  detail=re.sub(r'ChannelID \{ id: (\d+) \}',r'ch\1',detail)
  # retain functional expression and bounds; discard repetitive shape metadata
  extra=[]
  for key in ['storage_limit','passthrough','self_loop_repeat','accum_rank','retile','st_from_input']:
   m=re.search(r'\b'+key+r': ([^,}]+)',s)
   if m:extra.append(key+'='+m[1].strip())
  nodes.append([n['id'],oi[kind],detail[:1600],'; '.join(extra)])
 owner=owners.get(gid)
 groups.append([gid,phase.get(gid,[]),*native['router'],native['compute_type'],native['sid'],g['template'],nodes,owner])
edges=[[int(g),t['group'],t['port']] for g,n in r['native_configs'].items() for t in n['targets']]
assert len(groups)==len(r['native_configs'])
assert all(0<=a<len(groups) and 0<=b<len(groups) for a,b,_ in edges)
data=dict(phases=phases,ops=ops,groups=groups,edges=edges,engines=r['schedule']['engines'],ranks=r['physical_ranks'],queries=r['query_trees'],reductions=r['reduction_routes'],kv=r['kv_readers'])
from audit_chiplet_links import audit as audit_native_links
data['phaseAudit']=audit_native_links(a.out)['per_phase']
data['topology']=manifest['flashdecode'].get('reduction_topology','tree')
data['broadcasts']=[[e['source'],e['destination']] for e in audit(a.out)['edges']]
audit_path=p/'output-completion-audit.json'
completion='Hardware completion pending'
if audit_path.exists():
 layer=json.loads(audit_path.read_text())['layer']
 completion=str(layer['execution_cycles'])+' execution cycles, output completion verified'
data['provenance']=completion+' · regular PMU · '+str(len(groups))+' configurations · '+str(len(edges))+' native target entries.'
b=base64.b64encode(gzip.compress(json.dumps(data,separators=(',',':')).encode())).decode()
template=(Path(__file__).parent/'templates/fabric_explorer.html').read_text()
fragment=template.replace('__DATA__',b)
assert len(fragment.encode())<1_000_000
a.output.parent.mkdir(parents=True,exist_ok=True)
a.output.write_text(fragment)
print(a.output, 'groups',len(groups),'edges',len(edges))
