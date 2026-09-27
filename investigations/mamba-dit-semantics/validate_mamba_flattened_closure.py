"""Numerical regression for the explicitly normalized flattened-lane model."""
import argparse
import json
import torch
import mamba_layer as model

parser=argparse.ArgumentParser()
parser.add_argument('--out',required=True)
parser.add_argument('--states',action='store_true')
args=parser.parse_args()
original=model.make_inputs

def nontrivial_d(*a,**kw):
    p,x=original(*a,**kw)
    generator=torch.Generator().manual_seed(913)
    p['D']=torch.randn(p['D'].shape,generator=generator)*.7+.3
    return p,x

model.make_inputs=nontrivial_d
result=model.run(args.out,length=16,schedule='scan',tensor_parallel=4,
    state_parallel=4,state_diagnostics=args.states,activation_parallel=8,
    delta_parallel=4,balanced_conv=True,defer_gating=True,precompute_update=True,
    gate_parallel=4,projection_output_shards=True,output_projection_parallel=8,
    norm_parallel=2,conv_parallel=2,separate_conv_activation=True,
    compact_loop_frames=True)
print(json.dumps(result,indent=2))
