"""Recount selected frontend graphs without simulation or implicit file writes.
Requires the repository's Python dependencies and built step_perf extension.
"""
import argparse
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / relative) for relative in (
    'investigations/new-models', 'investigations/mamba-dit-semantics',
    'investigations/dflash-layer', 'step_tl/src', 'step_tl/src/proto', 'step_tl')]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output', type=Path, help='write JSON here instead of stdout')
args = parser.parse_args()
import torch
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
text = json.dumps(result, indent=2) + '\n'
if args.output is None:
    sys.stdout.write(text)
else:
    args.output.write_text(text)
