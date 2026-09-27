"""Run sequentially only during a naturally memory-safe production-build window."""
from pathlib import Path
import argparse,shutil,subprocess,time,json,re,hashlib,os
p=argparse.ArgumentParser();p.add_argument('variant',choices=['baseline','packed-priority','packed-noinline','combined-pure']);a=p.parse_args()
root=Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/new-models-main-integration');base=Path('/tmp/pmu-worktree-profile');d=base/a.variant
for sub in ['bsv','cxx']:(d/sub).mkdir(exist_ok=True)
paths=[str(d/'src')]+[str(x) for x in sorted((d/'src').rglob('*')) if x.is_dir()]+[str(d/'layout')]
cmd=['/usr/bin/time','-l','/Users/konstantinhossfeld/bluespec_compiler/bin/bsc','+RTS','-K3G','-s','-RTS','-sim','-u','-v','-show-stats','-show-schedule','-aggressive-conditions','-steps','20000000','-steps-warn-interval','5000000','-cpp','-Xcpp','-Wno-invalid-pp-token','-bdir',str(d/'bsv'),'-simdir',str(d/'cxx'),'-info-dir',str(d/'bsv'),'-p','+:'+':'.join(paths)]
for definition in ['SIM_SCALAR_BITS=1','DAM_CONFIG_BITS=8192','CHIPLET_SYSTEM','CHIPLET_GRID_N=1','CHIPLET_GRID_X=4','CHIPLET_GRID_Y=4','NODE_LAYOUT','OFFCHIP_EXTERNAL_POOL','HYBRID_VC','HYBRID_SYSTEM_SOURCE_SLOTS=320']:cmd+=['-D',definition]
cmd+=['-g','mkSynthBSV_PMU',str(d/'src/SMU/SynthBSV_PMU.bsv')]
(d/'command.json').write_text(json.dumps(cmd,indent=2))
manifest={str(f.relative_to(d)):hashlib.sha256(f.read_bytes()).hexdigest() for tree in ('src','layout') for f in (d/tree).rglob('*.bsv')}
(d/'source-manifest.json').write_text(json.dumps(manifest,indent=2))
start=time.monotonic();started_at=time.time();load_before=os.getloadavg()
(d/'memory-before.txt').write_text(subprocess.run(['memory_pressure','-Q'],capture_output=True,text=True).stdout)

with (d/'core-build.log').open('w') as f:r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL="C"),stdout=f,stderr=subprocess.STDOUT)
result={'variant':a.variant,'wall_seconds':time.monotonic()-start,'started_at':started_at,'finished_at':time.time(),'exit':r.returncode,'system_load_before':load_before,'system_load_after':os.getloadavg(),'logical_cpu_count':os.cpu_count()}
log=(d/'core-build.log').read_text(errors='replace')
for k,pat in [('allocated_bytes',r'([\d,]+) bytes allocated'),('max_live_heap_bytes',r'([\d,]+) bytes maximum residency'),('peak_rss_bytes',r'(\d+)  maximum resident set size')]:
 m=re.search(pat,log);result[k]=int(m[1].replace(',','')) if m else None
m=re.search(r'([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys',log)
if m:result.update(time_real_seconds=float(m[1]),user_cpu_seconds=float(m[2]),system_cpu_seconds=float(m[3]))
m=re.search(r'GC\s+time\s+([\d.]+)s\s+\(\s*([\d.]+)s elapsed',log)
if m:result.update(gc_cpu_seconds=float(m[1]),gc_wall_seconds=float(m[2]))
schedule=d/'bsv/mkSynthBSV_PMU.sched'
if schedule.exists():result['generated_rules']=len(re.findall(r'^Rule:',schedule.read_text(),re.M))
result['artifacts']={str(f.relative_to(d)):{'bytes':f.stat().st_size,'mtime':f.stat().st_mtime} for f in (d/'bsv').iterdir() if f.suffix in ('.bo','.ba','.sched')}
result['timing_scope']='Cold mkSynthBSV_PMU build including package dependencies; per-module mtimes and verbose stages retained.'
(d/'memory-after.txt').write_text(subprocess.run(['memory_pressure','-Q'],capture_output=True,text=True).stdout)
(d/'core-result.json').write_text(json.dumps(result,indent=2));print(json.dumps(result),flush=True)

