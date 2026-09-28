"""Recount final selected frontend graphs; run from the repository root with
step_py/native extension and model directories on PYTHONPATH. Does not simulate
or modify selected artifacts. Prints JSON (also writes /tmp/final-roofline-counts.json).
"""
import sys,json,torch
sys.path.insert(0,'investigations/new-models')
import tiny_roofline as r
from mamba_layer import make_inputs,build
from config import Config
from layer import make_inputs as di,build as db
torch.set_num_threads(1)
p,x=make_inputs(16,42)
m=build(p,x,schedule='scan',tensor_parallel=4,state_parallel=4,state_diagnostics=False,activation_parallel=8,delta_parallel=4,balanced_conv=True,defer_gating=True,precompute_update=True,gate_parallel=4,projection_output_shards=True,output_projection_parallel=8,norm_parallel=2,conv_parallel=2,separate_conv_activation=True,compact_loop_frames=True)
c=Config(schedule='rolled-staged',dtype='float32',tensor_parallel=4,mlp_partition='intermediate',attention_parallel=2)
d=db(c,*di(c))
result={name:{'production':r.roofline(g),'with_diagnostics':r.roofline(g,True)} for name,g in [('mamba',m),('dflash',d)]}
for name,cycles in [('mamba',14061),('dflash',390310)]:
    result[name]['hardware_execution_cycles']=cycles
    for mode in ['production','with_diagnostics']:
        counts=result[name][mode]
        counts['read_bandwidth_fraction']=counts['read_tiles']/(2*cycles)
        counts['gemm_peak_fraction']=counts['gemm_tiles']/(16*cycles)
open('/tmp/final-roofline-counts.json','w').write(json.dumps(result,indent=2))
print(json.dumps(result,indent=2))
