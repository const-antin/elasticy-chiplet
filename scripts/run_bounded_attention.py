#!/usr/bin/env python3
"""Reproduce bounded spatial GPT-OSS attention on 64 regular-PMU chiplets."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
ROOT=Path(__file__).resolve().parents[1]

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('stage',choices=['build','encode','hardware','audit'])
    p.add_argument('--out',type=Path,required=True)
    p.add_argument('--context',type=int,default=2048)
    p.add_argument('--hp',type=int,choices=[1,2,4,8],default=8)
    p.add_argument('--pnr',type=Path,default=ROOT/'hwsim/target/release/pnr')
    p.add_argument('--run',type=Path)
    p.add_argument('--timeout',type=int,default=14400)
    a=p.parse_args();out=a.out.resolve();step=out/'step';hw=out/'hwsim'
    os.environ.update(BOUNDED_CONTEXT=str(a.context),BOUNDED_HP=str(a.hp),BOUNDED_CHUNKS='8',
        HWSIM_CHIPLET_MODE='1',HWSIM_CHIPLET_GRID_X='8',HWSIM_CHIPLET_GRID_Y='8',HWSIM_CHIPLET_GRID_N='4',
        HWSIM_CHIPLET_ANNEAL_MODE='two_stage',HWSIM_ANNEAL_ITERS='5000',HWSIM_PACK_ITERS='40000',
        HWSIM_PACK_REPAIR_INCUMBENT='1',HWSIM_NO_UPSTREAM_BARRIER_SPLICE='1',HWSIM_PASSTHROUGH_PHASE_TILES='{"1":64}',HWSIM_IO_PREFETCH_TILES='8',
        HWSIM_PLACER_SEED='42',HWSIM_PACK_SEED='42',HWSIM_DUMP_PACKING_DETAILS='1',
        HWSIM_REUSE_BOUNDARY_PMU_SLOTS='1',HWSIM_PACK_OWNER_RESERVATIONS='{"1":{"PMU":3}}',DAM_TRANSPORT_MODE='hybrid',DAM_MOCK_TENSOR_READS='1',
        DAM_MOCK_TENSOR_WRITES='1',DAM_TRACE_MEMORY_ADDRESSES='1',DAM_PROGRESS='1')
    paths=[ROOT/'step_tl/src/proto',ROOT/'step_tl/src',ROOT/'step_tl']
    sys.path[:0]=list(map(str,paths))
    os.environ['PYTHONPATH']=os.pathsep.join(map(str,paths))+os.pathsep+os.environ.get('PYTHONPATH','')
    def command(*args):subprocess.run(list(map(str,args)),cwd=ROOT,check=True)
    if a.stage=='build':
        if out.exists() and any(out.iterdir()):p.error('build requires a fresh output directory')
        import utils.draw_graph
        utils.draw_graph.save_graph_format=lambda *args,**kwargs:None
        import build_and_simulate
        build_and_simulate.compile_program('bounded_spatial_attention',out,42)
        os.environ['HWSIM_PACK_SNAPSHOT_OUT']=str(hw/'packing-snapshot.json')
        command(a.pnr.resolve(),'--pb',step/'bounded_spatial_attention.pb','--out-dir',hw)
    elif a.stage=='encode':
        from audit_bounded_attention import audit_generated
        (hw/'generated-address-audit.json').write_text(json.dumps(audit_generated(out),indent=2)+'\n')
        import emit_dfsim_reader_hex
        for spec in json.loads((step/'dfsim_reader_hex_plan.json').read_text()):
            if spec['reader_kind'] in ('metadata_gen','select_gen'):
                emit_dfsim_reader_hex._emit_spec(step,spec,random_readers=False,random_seed=42)
        command(sys.executable,ROOT/'scripts/encode_packed_chunks.py','--packed',hw/'graph/PackedConfigs.bsv',
            '--out-dir',hw/'encoder','--bsc-defs',
            '-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=8 -D CHIPLET_GRID_Y=8 -D CHIPLET_GRID_N=4 -D SIM_SCALAR_BITS=1',
            '--jobs','3')
        shutil.copy2(hw/'encoder/instructions.hex',step/'instructions.hex.encoded')
    elif a.stage=='hardware':
        import dam_backend,run_flow
        before=set((hw/'dam').glob('run-*'))
        ok,log=dam_backend.run(out,run_flow.ChipletConfig(grid_x=8,grid_y=8,grid_n=4,separate=True),
            repo_root=ROOT,max_cycles=2000000,timeout_secs=a.timeout,scalar_bits=1,opt_level=2,cache_memory=False)
        runs=set((hw/'dam').glob('run-*'))-before
        if not ok or len(runs)!=1:raise RuntimeError(f'hardware did not complete; inspect {log}')
        run=runs.pop()
        command(sys.executable,ROOT/'scripts/audit_bounded_attention.py','--out',out,'--run',run)
    else:
        if a.run is None:p.error('audit requires --run')
        command(sys.executable,ROOT/'scripts/audit_bounded_attention.py','--out',out,'--run',a.run.resolve())

if __name__=='__main__':main()
