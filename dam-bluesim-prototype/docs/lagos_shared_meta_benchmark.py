#!/usr/bin/env python3
"""Compare legacy and shared-meta DAM fabrics at one-bit scalar width and one mesh lane."""
import hashlib
import json
from pathlib import Path
import re
import shutil
import statistics
import sys

root=Path.cwd(); session=Path(sys.argv[1]).resolve()
sys.path.insert(0,str(root/'scripts'))
import dam_backend
baseline=root/'results/single-lane-n2-1l3xfyrm'
models={'legacy':baseline/'model','shared':session/'model'}
driver=session/'dam-bluesim-prototype/target/release/dam-bluesim-demo'
drivers={mode:driver for mode in models}
def digest(p): return hashlib.sha256(p.read_bytes()).hexdigest()
artifacts=[*drivers.values(),*[m/n for m in models.values() for n in dam_backend.artifact_names()]]
hashes={str(p):digest(p) for p in artifacts}
records=[]
for rep in range(1,4):
    for mode in (['legacy','shared'] if rep%2 else ['shared','legacy']):
        directory=session/'benchmark'/f'8x8-{mode}-{rep}'
        data=directory/'data'; data.mkdir(parents=True)
        for p in (root/'inputs-grid-n2').glob('*.hex'):
            if p.name!='23.hex': shutil.copy2(p,data/p.name)
        shutil.copy2((session/'encoder/instructions.hex') if mode=='shared' else (root/'results/scalar1-n2-pzrgahc9/encoder/instructions.hex'),data/'instructions.hex')
        cfg=dict(grid_x=8,grid_y=8,grid_n=2,model=str(models[mode]/'node'),instructions=str(data/'instructions.hex'),data_dir=str(data),run_dir=str(directory),credits=1,period=1,bypass=False,max_cycles=4096,epoch_cycles=256,quiet_cycles=20)
        config=directory/'config.json'; config.write_text(json.dumps(cfg))
        print(f'RUN {mode} rep={rep}',flush=True)
        assert dam_backend.run_process(['taskset','-c','0-71',str(drivers[mode]),'fabric',str(config)],root,directory/'driver.log',1800)==0,directory
        assert not dam_backend.merge_logs(directory,directory/'merged.log',64),directory
        r=json.loads((directory/'report.json').read_text())
        assert r['global_done_cycle']<r['simulated_cycles'] and r['observed_quiet_cycles']>=20,r
        assert r['channel_depth']==20 and r['instructions']==23
        assert r['directed_channels']==2464,r['directed_channels']
        assert len(r['nodes'])==64 and len({n['pid'] for n in r['nodes']})==64
        assert all(n['location_acknowledged'] and n['configs_written']==23 and n['simulated_cycles']==r['simulated_cycles'] for n in r['nodes'])
        assert digest(data/'23.hex')=='4c8db3d0d3cae3bde7d4d8111e62e01fab522e91ffc7ceb14c7cde34a8db08f0',directory
        cpus=[]
        for i in range(64):
            cpu,=re.findall(r'DAM_NODE_TIMING cpu_ns=(\d+)',(directory/f'chip_{i}.log').read_text())
            cpus.append(int(cpu)/1e9)
        row=dict(mode=mode,repetition=rep,run_dir=str(directory),wall_seconds=r['wall_seconds'],cycles_per_second=r['simulated_cycles']/r['wall_seconds'],worker_cpu_seconds=sum(cpus),max_worker_cpu_seconds=max(cpus),output_sha256=digest(data/'23.hex'),**{k:r[k] for k in ['simulated_cycles','start_cycle','global_done_cycle','boundary_transfers','directed_channels']})
        records.append(row)
        (session/'samples.json').write_text(json.dumps(records,indent=2))
        print('PASS '+json.dumps(row),flush=True)
assert hashes=={str(p):digest(p) for p in artifacts}
medians={mode:{k:statistics.median(r[k] for r in records if r['mode']==mode) for k in ['cycles_per_second','wall_seconds','worker_cpu_seconds','max_worker_cpu_seconds']} for mode in models}
summary=dict(validation='PASS: completion, unchanged numerical output, initialized workers, channel count, stable artifacts',runs=records,medians=medians,throughput_speedup=medians['shared']['cycles_per_second']/medians['legacy']['cycles_per_second'],wall_speedup=medians['legacy']['wall_seconds']/medians['shared']['wall_seconds'],artifact_sha256=hashes,affinity='0-71: 72 physical cores, no SMT',scalar_bits=1)
(session/'summary.json').write_text(json.dumps(summary,indent=2))
print('SUMMARY '+str(session/'summary.json'),flush=True)
