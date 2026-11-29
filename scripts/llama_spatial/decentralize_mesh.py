"""Reassociate existing Add trees into two-dimensional neighbor reductions; no new reads.

The multiset of labelled partial products is checked at every original root.
This proves sum membership, not floating-point bit equivalence: order changes.
No operator, stream shape, tile dtype, or phase is added or removed.
"""
from pathlib import Path
from collections import Counter,defaultdict
import json,hashlib,shutil,sys,copy
from .schema import graph_pb2

sha=lambda b:hashlib.sha256(b).hexdigest()
def inputs(op):
 for f,v in getattr(op,op.WhichOneof('op_type')).ListFields():
  if f.name in ('input_id','input_id1','input_id2'):yield v
  elif f.name=='input_id_list':yield from v
def distance(a,b,cols):return abs(a//cols-b//cols)+abs(a%cols-b%cols)
def neighboring_path(sites,cols):
 rows=defaultdict(list)
 for r in sorted(sites):rows[r//cols].append(r)
 path=[]
 for i,(y,xs) in enumerate(sorted(rows.items())):path.extend(xs if i%2==0 else xs[::-1])
 assert len(path)==len(sites) and len(set(path))==len(path)
 assert all(distance(a,b,cols)==1 for a,b in zip(path,path[1:])),('non-contiguous source region',sites)
 return path
def transform(source,dest):
 assert not dest.exists()
 raw=(source/'llama_parallel.pb').read_bytes();g=graph_pb2.ProgramGraph.FromString(raw)
 before={o.id:copy.deepcopy(o) for o in g.operators};ops={o.id:o for o in g.operators}
 m=json.loads((source/'manifest.json').read_text());c=json.loads((source/'parallel-kernel-contract.json').read_text());attrs=c['nodes']
 assert sha(raw)==m['source_pb_sha256']==c['source_pb_sha256']
 cols=next(iter(ops.values())).chiplet_placement.grid_cols;rows=next(iter(ops.values())).chiplet_placement.grid_rows
 users=defaultdict(set)
 for o in g.operators:
  for i in inputs(o):users[i].add(o.id)
 def role(i):return attrs.get(str(i),{}).get('role')
 def rank(i):return ops[i].chiplet_placement.shard
 def move(i,r):
  ops[i].chiplet_placement.shard=r
  if str(i) in attrs:attrs[str(i)]['rank']=r
 roots=[r for r in c['reductions'] if r['role'] in {'q_sum','k_sum','v_sum','output_input_sum','gate_sum','up_sum','down_sum','norm2_reduce'}]
 old_roots=copy.deepcopy(roots);proof=[];counts=Counter();changed=set()
 for root in sorted(roots,key=lambda r:(r['phase'],r['role'],r['node_id'])):
  rid=root['node_id'];rr=root['role'];adds=[];leaves=[]
  def visit(i):
   o=ops[i]
   if role(i)==rr and o.WhichOneof('op_type')=='binarymap' and o.binarymap.func.HasField('add'):
    visit(o.binarymap.input_id1);visit(o.binarymap.input_id2);adds.append(i)
   else:leaves.append(i)
  visit(rid);assert adds[-1]==rid and len(adds)==len(leaves)-1 and len(set(adds))==len(adds)
  assert all(users[i]<={*adds} for i in adds if i!=rid),'shared interior Add'
  assert not changed.intersection(adds)
  dtype=ops[rid].binarymap.dtype_out
  assert all(ops[i].binarymap.dtype_a==ops[i].binarymap.dtype_b==ops[i].binarymap.dtype_out==dtype for i in adds)
  assert all(ops[i].group_id==root['phase'] for i in adds)
  byrank=defaultdict(list)
  for i in leaves:byrank[rank(i)].append(i)
  key=(rr,tuple(sorted(byrank)));path=neighboring_path(byrank,cols)
  if counts[key]%2:path.reverse()
  counts[key]+=1
  pool=iter(adds);new_edges=[];depth={i:0 for i in leaves};local={}
  def add(a,b,r):
   i=next(pool);o=ops[i];o.binarymap.input_id1=a;o.binarymap.input_id2=b;move(i,r)
   depth[i]=1+max(depth[a],depth[b]);new_edges.extend([(a,i),(b,i)])
   assert distance(rank(a),r,cols)<=1 and distance(rank(b),r,cols)<=1
   return i
  for r in path:
   v=byrank[r][0]
   for b in byrank[r][1:]:v=add(v,b,r)
   local[r]=v
  ys=sorted({r//cols for r in byrank});xs=sorted({r%cols for r in byrank})
  assert set(byrank)=={y*cols+x for y in ys for x in xs}, 'Expected rectangular source region'
  alternate=(counts[key]-1)%2
  root_x=xs[len(xs)//2 if alternate else (len(xs)-1)//2]
  root_y=ys[len(ys)//2 if alternate else (len(ys)-1)//2]
  def reduce_line(sites,values,root_site):
   # Both arms run independently. Only their final values meet at the root.
   pos=sites.index(root_site);parts=[values[root_site]]
   for arm in [sites[:pos],sites[pos+1:][::-1]]:
    if not arm:continue
    v=values[arm[0]]
    for r in arm[1:]:v=add(v,values[r],r)
    parts.append(v)
   # Join earlier-ready operands first; this minimizes the remaining Add depth.
   while len(parts)>1:
    parts.sort(key=lambda i:(depth[i],i));a,b=parts[:2]
    parts=[*parts[2:],add(a,b,root_site)]
   return parts[0]
  row_values={}
  for y in ys:
   line=[y*cols+x for x in xs]
   row_values[y*cols+root_x]=reduce_line(line,local,y*cols+root_x)
  acc=reduce_line([y*cols+root_x for y in ys],row_values,root_y*cols+root_x)
  assert acc==rid and next(pool,None) is None
  def terms(i):
   if i not in adds:return Counter({i:1})
   o=ops[i].binarymap;return terms(o.input_id1)+terms(o.input_id2)
  assert terms(rid)==Counter(leaves),'missing or duplicate partial products'
  root['target']=rank(rid);changed.update(adds)
  proof.append({'role':rr,'phase':root['phase'],'root':rid,'old_root':before[rid].chiplet_placement.shard,'new_root':rank(rid),'leaves':len(leaves),'additions':len(adds),'max_add_depth':depth[rid],'max_edge_hops':max(distance(rank(a),rank(b),cols) for a,b in new_edges),'sites':path,'topology':'2D inward row/column reduction','root_coordinate':[root_y,root_x]})
 # A split Gate/Up projection's elementwise consumers belong beside their
 # matching partial sums, not at the former global reduction anchor.
 swiglu_phase=next(p.group_id for p in g.phases if p.name=='swiglu')
 remaining={o.id for o in g.operators if o.group_id==swiglu_phase};moved_swiglu=[]
 while remaining:
  ready=[i for i in sorted(remaining) if not (set(inputs(ops[i]))&remaining)]
  assert ready,'SwiGLU dependency cycle'
  for i in ready:
   deps=list(inputs(ops[i]));sites={rank(j) for j in deps};assert len(sites)==1,(i,sites)
   r=sites.pop();move(i,r);moved_swiglu.append(i);remaining.remove(i)
 m['reductions']=copy.deepcopy(c['reductions'])
 for stream in m['streams']:
  if 'rank' in stream and stream['node_id'] in ops:stream['rank']=rank(stream['node_id'])
 # Verify all non-Add payloads, all readers, and all stream contracts survived.
 for i,o in ops.items():
  normalized=copy.deepcopy(o);normalized.chiplet_placement.CopyFrom(before[i].chiplet_placement)
  if i in changed:
   normalized.binarymap.input_id1=before[i].binarymap.input_id1;normalized.binarymap.input_id2=before[i].binarymap.input_id2
  assert normalized==before[i],('non-placement/non-reassociation edit',i)
 raw_new=g.SerializeToString(deterministic=True);m['source_pb_sha256']=c['source_pb_sha256']=sha(raw_new)
 stats={}
 for rr in sorted({p['role'] for p in proof}):
  ids=[i for i in changed if role(i)==rr];old=Counter(before[i].chiplet_placement.shard for i in ids);new=Counter(rank(i) for i in ids)
  stats[rr]={'additions':len(ids),'max_before':max(old.values()),'max_after':max(new.values()),'mean':len(ids)/(rows*cols),'by_chiplet':[new[i] for i in range(rows*cols)],'max_edge_hops':max(p['max_edge_hops'] for p in proof if p['role']==rr),'max_add_depth':max(p['max_add_depth'] for p in proof if p['role']==rr)}
 report={'source_pb_sha256':sha(raw),'revised_pb_sha256':sha(raw_new),'chiplets':rows*cols,'grid':[rows,cols],'changed_additions':len(changed),'roots':proof,'roles':stats,'swiglu_operators':len(moved_swiglu),'all_original_reads_unchanged':True,'all_original_operator_payloads_unchanged_except_add_operands_and_placement':True,'sum_membership_exact':True,'floating_point_bit_equivalence_claimed':False,'routing_scope':'Every edge INTO the selected Add operators is local or one mesh hop. Other graph edges remain separately audited.'}
 dest.parent.mkdir(parents=True,exist_ok=True);shutil.copytree(source,dest)
 (dest/'llama_parallel.pb').write_bytes(raw_new)
 for name,data in [('manifest.json',m),('parallel-kernel-contract.json',c),('neighbor-reductions.json',report)]: (dest/name).write_text(json.dumps(data,indent=2)+'\n')
 return report
