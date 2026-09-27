"""Frozen whole-node benchmark. Prepare is light; run requires parent coordination."""
import argparse, hashlib, io, json, os, re, subprocess, sys, tarfile, time
from pathlib import Path
REPO = Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/pmu-compile-experiments')
PRODUCTION = REPO.parent/'new-models-main-integration'
BASE = Path('/tmp/pmu-whole-node-profile')
REVISIONS = {'baseline':'fc2d79c6', 'combined':'c96c2d2f15358963bd470cedfdec11f982ccd1d6'}
p=argparse.ArgumentParser(); p.add_argument('action',choices=['prepare','run']); p.add_argument('variant',choices=list(REVISIONS)); a=p.parse_args()
d=BASE/a.variant; source=d/'source'; output=d/'build'
if a.action=='prepare':
    if d.exists(): raise SystemExit(f'Refusing to replace existing snapshot {d}')
    source.mkdir(parents=True)
    def extract(repo, revision, dest, paths=()):
        raw=subprocess.check_output(['git','-C',str(repo),'archive',revision,*paths])
        with tarfile.open(fileobj=io.BytesIO(raw)) as tar: tar.extractall(dest,filter='data')
    extract(REPO,REVISIONS[a.variant],source,('elasticy/src','elasticy/res','elasticy/sim/dam/build','elasticy/sim/dam/node','elasticy/test','designs'))
    contrib=source/'elasticy/bsc-contrib'; contrib.mkdir(parents=True,exist_ok=True)
    extract(PRODUCTION/'elasticy/bsc-contrib','3df92cf133863c68550189fad1a782517a26c9f1',contrib,('Libraries',))
    files={str(f.relative_to(source)):hashlib.sha256(f.read_bytes()).hexdigest() for f in sorted(source.rglob('*')) if f.is_file()}
    (d/'snapshot.json').write_text(json.dumps({'revision':REVISIONS[a.variant],'contrib_revision':'3df92cf133863c68550189fad1a782517a26c9f1','files':files},indent=2))
    print(d); raise SystemExit(0)
manifest=json.loads((d/'snapshot.json').read_text())
for name,digest in manifest['files'].items():
    assert hashlib.sha256((source/name).read_bytes()).hexdigest()==digest,name
if output.exists(): raise SystemExit('Cold run requires absent build directory; preserve previous output.')
bsc='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
# Instrument only compiler diagnostics. Both sides use this identical wrapper.
wrapper=d/'bsc-profile'; wrapper.write_text('#!/bin/sh\nexec '+bsc+' +RTS -s -RTS -v -show-stats -show-schedule "$@"\n'); wrapper.chmod(0o755)
cmd=['/usr/bin/time','-l',sys.executable,str(source/'elasticy/sim/dam/build/build_node.py'),'--design',str(source/'designs/monolithic-n4-4x4.json'),'--node-class','9ea74373ac1d','--transport-mode','hybrid','--scalar-bits','1','--opt-level','0','--link-mode','ordinary','--jobs','2','--build-dir',str(output)]
(d/'command.json').write_text(json.dumps(cmd,indent=2))
env=dict(os.environ,LC_ALL='C',BSC=str(wrapper),CXX='/opt/homebrew/opt/llvm/bin/clang++')
start=time.time(); (d/'memory-before.txt').write_text(subprocess.check_output(['memory_pressure','-Q'],text=True))
with (d/'build.log').open('w') as log: result=subprocess.run(cmd,cwd=source,env=env,stdout=log,stderr=subprocess.STDOUT)
text=(d/'build.log').read_text(errors='replace')
metrics={'variant':a.variant,'revision':REVISIONS[a.variant],'start':start,'finish':time.time(),'exit':result.returncode,'cold':True,'cache_reuse':False,'scope':'Complete single-class node: dependencies, all synthesized BSV, Bluesim C++, compile/link, ABI probe. Not six-class full system.'}
metrics['wall_seconds']=metrics['finish']-start
m=re.search(r'([\d.]+) real\s+([\d.]+) user\s+([\d.]+) sys',text)
if m: metrics.update(time_real=float(m[1]),user_cpu=float(m[2]),system_cpu=float(m[3]))
m=re.search(r'(\d+)\s+maximum resident set size',text)
if m: metrics['peak_rss_bytes']=int(m[1])
metrics['compiler_allocated_bytes']=[int(s.replace(',','')) for s in re.findall(r'([\d,]+) bytes allocated',text)]
metrics['artifacts']={str(f.relative_to(output)):{'bytes':f.stat().st_size,'mtime':f.stat().st_mtime} for f in output.rglob('*') if f.is_file() and f.suffix in ('.bo','.ba','.sched','.cxx','.so')}
metrics['abi_probe_passed']=(output/'model.json').exists()
(d/'result.json').write_text(json.dumps(metrics,indent=2)); print(json.dumps({k:v for k,v in metrics.items() if k!='artifacts'}))
raise SystemExit(result.returncode)
