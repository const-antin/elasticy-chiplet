import argparse,torch,json,os,sys
from pathlib import Path
from end_to_end.gpt_oss_streamed import build_layer
from end_to_end.gpt_oss import GPTOSSConfig,synthetic_weights,reference_layer
p=argparse.ArgumentParser();p.add_argument('--batch',type=int,default=2);p.add_argument('--overlap',action='store_true');p.add_argument('--numeric',action='store_true');p.add_argument('--out',type=Path,required=True);a=p.parse_args()
a.out.mkdir(parents=True,exist_ok=True);os.chdir(a.out)
torch.manual_seed(42)
c=GPTOSSConfig(hidden_size=24,intermediate_size=16,num_attention_heads=4,num_key_value_heads=2,head_dim=8,num_experts=8,experts_per_token=4,sliding_window=4,rope_scaling_factor=1)
w=synthetic_weights(c,device='cpu');x=torch.randn(a.batch,24);k=torch.randn(a.batch,33,2,8);v=torch.randn_like(k)
e=[reference_layer(x[b:b+1],k[b],v[b],w,c,layer_index=1) for b in range(a.batch)]
r=build_layer(x,k,v,w,[t['selected_experts'] for t in e],c,layer_index=1,tensor_parallel=4,expert_parallel=1,live_topk=True,attention_grid_shape=(2,2),head_parallel_degree=2,sequence_parallel_degree=2,attention_local_chunks=8,attention_feedback_buffer=True,neighbor_collectives=True,reduction_topology='linear',store_prefix='layer',overlap_attention_merge=a.overlap)
assert r.output.stream.stream_dtype.shape==(a.batch,24),r.output.stream
assert len(r.graph.graph['live_topk_requests'])==1
assert r.expert_kernel.schedule['batch_size']==a.batch
kv=[m for m in r.manifest if m['category']=='kv_read']
assert len(kv)==8, len(kv)
assert sum(m['useful_bytes'] for m in kv)==2*a.batch*33*c.num_key_value_heads*c.head_dim*4
ph=r.graph.graph['flashdecode']['phase_groups']
assert (ph['local']==ph['global_merge'])==a.overlap
if a.numeric:
 from test_gpt_oss_flashdecode import run_numeric
 import numpy as np
 run_numeric(r.graph,a.out.resolve())
 actual=torch.from_numpy(np.load('layer_output.npy')).reshape(a.batch,24)
 torch.testing.assert_close(actual,torch.cat([t['output'] for t in e]),atol=4e-5,rtol=4e-4)
print(json.dumps(dict(batch=a.batch,overlap=a.overlap,nodes=len(r.graph),traffic=r.traffic_bytes(),numeric=a.numeric)))
