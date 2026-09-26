"""Analyze existing compiled candidate; optional independent numerical STeP check. No hardware builds."""
import argparse
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parent))
from verify_groups import check
from sweep import io_work


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--tiles', type=int, nargs=3, default=[1024,256,256])
    p.add_argument('--functional', action='store_true')
    args = p.parse_args()
    m,k,n = args.tiles
    out = ROOT/'example/out/mmu-three-buffer/tiling-study'/f'm{m}_k{k}_n{n}'
    cfg = out/'hwsim/graph/PackedConfigs.bsv'
    groups = check(cfg)
    text = cfg.read_text()
    blocks = re.findall(r'ReconfigurableMATMUL_2BUF_1BUF_Config config_(\d+) = .*?\{\n(.*?)\n\s*\};',text,re.S)
    configs=[]
    for gid,body in blocks:
        stages={}
        for name in ('pmu1','pmu2','pmu3'):
            value=re.search(r'^    '+name+r': (.*),$',body,re.M)[1]
            fields={key:int(re.search(r'\b'+key+r': (\d+)',value)[1]) for key in ('rank','storage_limit','size_hint')}
            fields['repeat_count']=int(re.search(r'repeat_cfg: RepeatConfig \{ count: (\d+)',value)[1])
            stages[name]=fields
        configs.append(dict(group_id=int(gid),stages=stages))
    io=io_work(cfg)
    reads=sum(x['bf16_bytes'] for x in io if x['direction']=='read')
    writes=sum(x['bf16_bytes'] for x in io if x['direction']=='write')
    report=dict(logical_tile_mkn=args.tiles,group_count=len(groups),configs=configs,
                read_bf16_bytes=reads,write_bf16_bytes=writes,
                io_groups=io,useful_flops=2*1024**3,compute_min_cycles=16384,
                intended_shared_pool_memory_min_cycles=max(reads/1024,writes/512),
                numerical_step='not run')
    if args.functional:
        for path in (ROOT/'step_tl/src',ROOT/'step_tl/src/proto',ROOT/'example/programs'):
            sys.path.insert(0,str(path))
        import numpy as np
        import torch
        from sim import simulate,HBMConfig,SimConfig
        from mmu_three_buffer_spatial import build_graph
        torch.set_num_threads(2)
        os.environ.update(MMU_GEMM_SIZE='1024',**{'MMU_TILE_'+a:str(v) for a,v in zip('MKN',args.tiles)})
        functional=out/'functional'
        functional.mkdir(exist_ok=True)
        os.chdir(functional)
        graph=build_graph(42)
        simulate(graph,False,HBMConfig(64,32,2,2,1,14),SimConfig(channel_depth=2,functional_sim=True),'spatial.pb')
        gen=torch.Generator().manual_seed(42)
        x=torch.randn(1024,1024,generator=gen)
        w=torch.randn(1024,1024,generator=gen)*1024**-0.5
        actual=torch.from_numpy(np.load('output.npy')).reshape(1024,1024)
        expected=x@w.T
        torch.testing.assert_close(actual,expected,atol=2e-5,rtol=2e-4)
        report['numerical_step']='passed'
        report['max_abs_error']=float((actual-expected).abs().max())
    (out/'tiling-analysis.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps({k:v for k,v in report.items() if k not in ('configs','io_groups')},indent=2))


if __name__=='__main__':
    main()
