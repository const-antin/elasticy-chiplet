import json,torch,collections
from end_to_end.gpt_oss import GPTOSSConfig,synthetic_weights
from end_to_end.gpt_oss_compact import build_layer
c=GPTOSSConfig();w=synthetic_weights(c);rows=[]
for b in (1,2,4,8,16):
 x=torch.empty(b,c.hidden_size,device='meta');k=torch.empty(b,131071,8,64,device='meta')
 r=build_layer(x,k,k,w,[[0,1,2,3]]*b,c,layer_index=1,tensor_parallel=64,expert_parallel=1,live_topk=True,attention_grid_shape=(8,8),head_parallel_degree=8,sequence_parallel_degree=8,attention_local_chunks=8,attention_feedback_buffer=True,neighbor_collectives=True,reduction_topology='linear',shard_tile_multiple=16,overlap_attention_merge=True)
 count=collections.Counter(type(n).__name__ for n in r.graph)
 row=dict(batch=b,nodes=len(r.graph),operators=dict(count),phases=sorted(set(n.group_id for n in r.graph)),topk=sum(type(getattr(n,'fn',None)).__name__=='TopKMultihot' for n in r.graph),kv_readers=sum(e['category']=='kv_read' for e in r.manifest),kv_bytes=sum(e['bytes'] for e in r.manifest if e['category']=='kv_read'))
 rows.append(row);print(json.dumps(row),flush=True)
assert len({r['nodes'] for r in rows})==1, [r['nodes'] for r in rows]
assert len({r['operators']['RandomOffChipLoad'] for r in rows})==1
assert len({r['operators']['Scan'] for r in rows})==1
assert all(r['phases']==rows[0]['phases'] and r['topk']==1 and r['kv_readers']==128 for r in rows)
assert all(r['kv_bytes']==r['batch']*rows[0]['kv_bytes'] for r in rows)
open('validation/compact-overlap-shape-audit.json','w').write(json.dumps(dict(passed=True,rows=rows),indent=2))
