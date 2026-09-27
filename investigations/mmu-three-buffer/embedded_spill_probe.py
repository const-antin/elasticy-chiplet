#!/usr/bin/env python3
"""Rejected spill probe: 1280 source weight tiles stream without a weight buffer.

Generate and check the graph without building hardware. Current compiler emits
only size_hint16/80 embedded buffers, so this is NOT large-stream spill evidence.
The production DFlash workload remains the shared-credit fallback gate.
"""
import argparse, json, os, pathlib, sys
ROOT = pathlib.Path(__file__).resolve().parents[2]
for folder in ('step_tl/src', 'step_tl/src/proto'):
    sys.path.insert(0, str(ROOT/folder))
import numpy as np
import torch
from networkx import MultiDiGraph
from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear_Spatial, LinearTileConfig
from step_py.ops import OffChipStore
from sim import simulate, HBMConfig, SimConfig

def main():
    p=argparse.ArgumentParser();p.add_argument('--out',type=pathlib.Path,required=True);args=p.parse_args()
    output=args.out.resolve();output.mkdir(parents=True,exist_ok=True)
    torch.set_num_threads(2);g=torch.Generator().manual_seed(42)
    x=torch.randn(32,256,generator=g);w=torch.randn(1280,256,generator=g)*256**-.5
    graph=MultiDiGraph()
    result=Linear_Spatial(graph,x,w,LinearTileConfig(16,256,1280),comp_bw=8192,
        write_back_mu=True,grid_rows=1,grid_cols=1,share_weight_readers=True,
        spatial_activation_reads=True)
    OffChipStore(graph,result,par_dispatch=1,parallel_factor=1,store_file_name='output')
    graph=infer_broadcast(graph);os.chdir(output)
    native=simulate(graph,False,HBMConfig(64,32,2,2,1,14),
        SimConfig(channel_depth=2,functional_sim=True),'embedded_spill.pb')
    actual=torch.from_numpy(np.load('output.npy')).reshape(32,1280);reference=x@w.T
    torch.testing.assert_close(actual,reference,atol=2e-5,rtol=2e-4)
    report={'passed':True,'native_result':native,'weight_tile_count':1280,
        'mkn':[32,256,1280],'max_abs_error':float((actual-reference).abs().max()),
        'hardware_validated':False,'must_confirm_embedded_weight_size_hint':1280}
    (output/'results.json').write_text(json.dumps(report,indent=2,default=str)+'\n');print(json.dumps(report,default=str))
if __name__=='__main__':main()
