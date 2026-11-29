"""Measure graph depth; these are operator stages, not simulated clock cycles."""
from pathlib import Path
from collections import defaultdict
import json,sys,functools
from .schema import graph_pb2

def inputs(op):
 for f,v in getattr(op,op.WhichOneof('op_type')).ListFields():
  if f.name in ('input_id','input_id1','input_id2'):yield v
  elif f.name=='input_id_list':yield from v
def measure(r):
 g=graph_pb2.ProgramGraph.FromString((r/'llama_parallel.pb').read_bytes());c=json.loads((r/'parallel-kernel-contract.json').read_text());ops={o.id:o for o in g.operators};attrs=c['nodes'];cols=c['parallelism']['grid'][1]
 def hops(a,b):
  a=ops[a].chiplet_placement.shard;b=ops[b].chiplet_placement.shard
  return abs(a//cols-b//cols)+abs(a%cols-b%cols)
 result={}
 for role in ['norm1_reduce','q_sum','k_sum','v_sum','output_input_sum','norm2_reduce','gate_sum','up_sum','down_sum']:
  nodes={i for i,o in ops.items() if attrs.get(str(i),{}).get('role')==role and o.WhichOneof('op_type')=='binarymap' and o.binarymap.func.HasField('add')}
  consumed={j for i in nodes for j in inputs(ops[i]) if j in nodes};roots=nodes-consumed
  @functools.lru_cache(None)
  def depth(i):
   if i not in nodes:return (0,0)
   deps=list(inputs(ops[i]));return (1+max(depth(j)[0] for j in deps),max(depth(j)[1]+hops(j,i) for j in deps))
  result[role]={'additions':len(nodes),'roots':len(roots),'max_add_depth':max((depth(i)[0] for i in roots),default=0),'max_mesh_hops_on_path':max((depth(i)[1] for i in roots),default=0),'max_single_edge_hops':max((hops(j,i) for i in nodes for j in inputs(ops[i])),default=0)}
  assert result[role]['max_single_edge_hops']<=1
 # Stable attention merges are compound Max/Exp/Mul/Add stages. Count both
 # the merge phases and primitive Add/Max depth rather than conflating them.
 merge_phases={p.group_id for p in g.phases if p.name.startswith('attention_merge')}
 normalize={p.group_id for p in g.phases if p.name=='attention_normalize'}
 allowed={i for i,o in ops.items() if o.group_id in merge_phases|normalize}
 @functools.lru_cache(None)
 def attention(i):
  if i not in allowed:return (0,0,0,0,0)
  o=ops[i];deps=list(inputs(o));prior=[attention(j) for j in deps]
  if not deps:return (0,0,0,0,0)
  add=int(o.WhichOneof('op_type')=='binarymap' and o.binarymap.func.HasField('add'))
  mx=int(o.WhichOneof('op_type')=='binarymap' and o.binarymap.func.HasField('max'))
  level=max(attention(j)[0]+int(o.group_id in merge_phases and ops[j].group_id!=o.group_id) for j in deps)
  return level,add+max(v[1] for v in prior),mx+max(v[2] for v in prior),1+max(v[3] for v in prior),max(attention(j)[4]+hops(j,i) for j in deps)
 roots=[x['node_id'] for x in c['reductions'] if x['role']=='attention_stable_merge'];vals=[attention(i) for i in roots]
 result['attention_stable_merge']={'roots':len(roots),'max_merge_levels':max(v[0] for v in vals),'max_primitive_add_depth':max(v[1] for v in vals),'max_primitive_max_depth':max(v[2] for v in vals),'max_all_operator_depth_including_normalize':max(v[3] for v in vals),'max_mesh_hops_on_path':max(v[4] for v in vals),'max_single_edge_hops':max(hops(j,i) for i in allowed for j in inputs(ops[i])),'modified':False}
 return result
