#!/usr/bin/env python3
"""Run pinned sweep placements on scalar1 hierarchical MMUs and hybrid DAM."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
ROOT=Path(__file__).resolve().parents[2]

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('candidates',nargs='+',type=Path);p.add_argument('--prewarm',action='store_true');a=p.parse_args()
    env=dict(os.environ,DAM_TRANSPORT_MODE='hybrid',DAM_BUILD_JOBS='2',CXX='/opt/homebrew/opt/llvm/bin/clang++',DAM_MOCK_TENSOR_READS='1',DAM_MOCK_TENSOR_WRITES='1',DAM_OFFCHIP_READ_REFILL='2',DAM_OFFCHIP_WRITE_REFILL='1',DAM_OFFCHIP_REFILL_PERIOD='1')
    if a.prewarm:
        subprocess.run([sys.executable,str(ROOT/'investigations/new-models/prewarm_dam_nodes.py'),'--transport-mode','hybrid','--opt-level','0'],cwd=ROOT,env=env,check=True)
    for cp in a.candidates:
        cp=cp.resolve();candidate=json.loads((cp/'candidate.json').read_text());placed=Path(candidate['selected_placement']);flow=cp/'flow';flow.mkdir(exist_ok=True)
        for name,target in [('step',cp/'step'),('hwsim',placed)]:
            link=flow/name
            if link.is_symlink():link.unlink()
            link.symlink_to(target,target_is_directory=True)
        prior=set((placed/'dam').glob('run-*'))
        manifest=dict(candidate=str(cp),graph_sha256=candidate['graph_sha256'],packed_configs_sha256=hashlib.sha256((placed/'graph/PackedConfigs.bsv').read_bytes()).hexdigest(),environment={k:env[k] for k in env if k.startswith('DAM_')},state='running')
        (cp/'hardware-result.json').write_text(json.dumps(manifest,indent=2)+'\n')
        cmd=[sys.executable,str(ROOT/'scripts/run_flow.py'),candidate['model'],'-e','--out-dir',str(flow),'--chiplets','--chiplet-grid-x','4','--chiplet-grid-y','4','--chiplet-grid-n','1','--design','monolithic-n4-4x4','--elasticy-backend','dam','--dam-scalar-bits','1','--dam-opt-level','0','--dam-max-cycles',('200000' if candidate['model']=='mamba' else '800000'),'--dam-timeout-secs','1800']
        print('START',cp,flush=True)
        with (cp/'hardware.log').open('w') as log:
            try:rc=subprocess.run(cmd,cwd=ROOT,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=2400).returncode
            except subprocess.TimeoutExpired:rc='timeout'
        runs=set((placed/'dam').glob('run-*'))-prior
        manifest.update(exit=rc,state='completed' if rc==0 else 'failed',run_dirs=[str(r) for r in runs])
        if len(runs)==1:
            report=next(iter(runs))/'report.json'
            if report.exists():manifest['report']=json.loads(report.read_text())
        (cp/'hardware-result.json').write_text(json.dumps(manifest,indent=2)+'\n');print('DONE',cp,rc,manifest.get('report',{}).get('execution_cycles'),flush=True)
if __name__=='__main__':main()
