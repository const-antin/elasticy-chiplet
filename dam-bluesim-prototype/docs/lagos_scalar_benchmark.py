#!/usr/bin/env python3
"""Encode identical configurations for the narrow model and compare simulation speed."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys

root=Path.cwd()
session=Path(sys.argv[1]).resolve()
sys.path.insert(0,str(root/'scripts'))
import dam_backend
model=session/'model'
encode_only='--encode-only' in sys.argv
if not encode_only: assert (model/'model.json').is_file()
baseline=root/'results/clang-o2-n2-1teyjp4v/model'
driver=root/'dam-bluesim-prototype/target/release/dam-bluesim-demo'
artifacts=[driver,*[m/n for m in [model,baseline] for n in dam_backend.artifact_names()]]
def digest(p): return hashlib.sha256(p.read_bytes()).hexdigest()
hashes={} if encode_only else {str(p):digest(p) for p in artifacts}
enc=session/'encoder'
enc.mkdir(exist_ok=True)
source=enc/'PackedConfigs.bsv'
s=(root/'inputs-grid-n2/PackedConfigs.bsv').read_text()
s=s.replace('import Types::*;', 'import InterconnectTypes::*; import Types::*;')
s=s.replace('$display("PackedConfigs: touched all configs (0..23)");', '$display("WIDTHS scalar=%0d tile=%0d flit=%0d config=%0d", valueOf(SizeOf#(Scalar)), valueOf(SizeOf#(Tile)), valueOf(SizeOf#(VCDataFlit)), valueOf(SizeOf#(AnyGroupConfig)));')
source.write_text(s)
paths=sorted({str(p.parent) for tree in ['src','res','bsc-contrib/Libraries'] for p in (session/'elasticy'/tree).rglob('*.bsv')})
common=['bsc','+RTS','-K3G','-RTS','-sim','-bdir',str(enc),'-simdir',str(enc),'-info-dir',str(enc),'-cpp','-Xcpp','-Wno-invalid-pp-token','-D','CHIPLET_SYSTEM','-D','CHIPLET_GRID_N=2','-D','CHIPLET_GRID_X=2','-D','CHIPLET_GRID_Y=2','-p',':'.join(['+',str(model/'bsv'),str(enc),*paths])]
with (enc/'build.log').open('w') as log:
    subprocess.run([*common,'-u','-g','mkPackedConfigsSmoke',str(source)],stdout=log,stderr=subprocess.STDOUT,check=True,cwd=enc)
    subprocess.run([*common,'-e','mkPackedConfigsSmoke','-o',str(enc/'encode')],stdout=log,stderr=subprocess.STDOUT,check=True,cwd=enc)
with (enc/'run.log').open('w') as log:
    subprocess.run([str(enc/'encode')],cwd=enc,stdout=log,stderr=subprocess.STDOUT,check=True)
print((enc/'run.log').read_text(),flush=True)
assert len((enc/'instructions.hex').read_text().splitlines())==24
if encode_only: raise SystemExit(0)
records=[]
for rep in range(1,4):
    for mode in (['scalar4','scalar1'] if rep%2 else ['scalar1','scalar4']):
        directory=session/f'8x8-{mode}-{rep}'
        data=directory/'data'; data.mkdir(parents=True)
        for p in (root/'inputs-grid-n2').glob('*.hex'):
            if p.name!='23.hex': shutil.copy2(p,data/p.name)
        if mode=='scalar1': shutil.copy2(enc/'instructions.hex',data/'instructions.hex')
        selected=model if mode=='scalar1' else baseline
        cfg=dict(grid_x=8,grid_y=8,grid_n=2,model=str(selected/'node'),instructions=str(data/'instructions.hex'),data_dir=str(data),run_dir=str(directory),credits=1,period=1,bypass=False,max_cycles=4096,epoch_cycles=256,quiet_cycles=20)
        config=directory/'config.json'; config.write_text(json.dumps(cfg))
        print(f'RUN {mode} rep={rep}',flush=True)
        assert dam_backend.run_process(['taskset','-c','0-71',str(driver),'fabric',str(config)],root,directory/'driver.log',1800)==0,directory
        assert not dam_backend.merge_logs(directory,directory/'merged.log',64),directory
        r=json.loads((directory/'report.json').read_text())
        assert r['global_done_cycle']<r['simulated_cycles'] and r['observed_quiet_cycles']>=20,r
        assert len(r['nodes'])==64 and len({n['pid'] for n in r['nodes']})==64
        assert all(n['location_acknowledged'] and n['configs_written']==23 and n['simulated_cycles']==r['simulated_cycles'] for n in r['nodes'])
        assert (data/'23.hex').is_file() and (data/'23.hex').stat().st_size>0
        cpus=[]
        for i in range(64):
            cpu,=re.findall(r'DAM_NODE_TIMING cpu_ns=(\d+)',(directory/f'chip_{i}.log').read_text())
            cpus.append(int(cpu)/1e9)
        row=dict(mode=mode,repetition=rep,run_dir=str(directory),wall_seconds=r['wall_seconds'],cycles_per_second=r['simulated_cycles']/r['wall_seconds'],worker_cpu_seconds=sum(cpus),max_worker_cpu_seconds=max(cpus),output_sha256=digest(data/'23.hex'),**{k:r[k] for k in ['simulated_cycles','start_cycle','global_done_cycle','boundary_transfers']})
        records.append(row)
        (session/'samples.json').write_text(json.dumps(records,indent=2))
        print('PASS '+json.dumps(row),flush=True)
assert hashes=={str(p):digest(p) for p in artifacts}
medians={mode:statistics.median(r['cycles_per_second'] for r in records if r['mode']==mode) for mode in ['scalar4','scalar1']}
summary=dict(validation='completion and workload progress checked; numerical equality intentionally not required',runs=records,median_cycles_per_second=medians,speedup=medians['scalar1']/medians['scalar4'],artifact_sha256=hashes,affinity='0-71: 72 physical cores, no SMT',transport='unchanged padded envelope')
(session/'summary.json').write_text(json.dumps(summary,indent=2))
print('SUMMARY '+str(session/'summary.json'),flush=True)
