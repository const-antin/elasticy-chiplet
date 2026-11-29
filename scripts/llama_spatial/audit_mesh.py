"""Independent protobuf-level checks, including deliberate negative fixtures."""
from pathlib import Path
from collections import Counter,defaultdict
import sys,json,copy,functools,hashlib
from .schema import graph_pb2

ROLES={'q_sum','k_sum','v_sum','gate_sum','up_sum','down_sum','output_input_sum','norm2_reduce'}
def check(before,after,contract):
 old={o.id:o for o in before.operators};new={o.id:o for o in after.operators};assert old.keys()==new.keys() and before.phases==after.phases
 attrs=contract['nodes'];add_ids={i for i,o in old.items() if attrs.get(str(i),{}).get('role') in ROLES and o.WhichOneof('op_type')=='binarymap' and o.binarymap.func.HasField('add')}
 for i,o in new.items():
  z=copy.deepcopy(o);z.chiplet_placement.CopyFrom(old[i].chiplet_placement)
  if i in add_ids:
   z.binarymap.input_id1=old[i].binarymap.input_id1;z.binarymap.input_id2=old[i].binarymap.input_id2
   cols=o.chiplet_placement.grid_cols;r=o.chiplet_placement.shard
   for j in [o.binarymap.input_id1,o.binarymap.input_id2]:
    a=new[j].chiplet_placement.shard
    assert abs(a//cols-r//cols)+abs(a%cols-r%cols)<=1,('long Add input',i,j)
  assert z==old[i],('operator payload changed',i)
  if o.WhichOneof('op_type') in {'linear_off_chip_load','random_off_chip_load','metadata_gen','scan'}:assert o==old[i],('reader or Scan changed',i)
 def evaluator(ops):
  active=set()
  @functools.lru_cache(None)
  def evaluate(i):
   assert i not in active,'cycle'
   if i not in add_ids:return Counter({i:1})
   active.add(i);o=ops[i].binarymap;r=evaluate(o.input_id1)+evaluate(o.input_id2);active.remove(i);return r
  return evaluate
 a,b=evaluator(old),evaluator(new)
 # Audit every labelled Add, including local sums omitted from reduction metadata.
 consumed={j for i in add_ids for j in (old[i].binarymap.input_id1,old[i].binarymap.input_id2) if j in add_ids}
 roots=sorted((add_ids-consumed)|{r['node_id'] for r in contract['reductions'] if r['role'] in ROLES})
 for i in roots:assert a(i)==b(i),('partial-product membership differs',i)
 return {'operators':len(new),'additions':len(add_ids),'roots':len(roots),'all_original_readers_and_scans_byte_identical':True,'all_reduction_input_edges_at_most_one_hop':True,'partial_products_exact_once':True}
