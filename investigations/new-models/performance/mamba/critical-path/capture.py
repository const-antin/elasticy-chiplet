#!/usr/bin/env python3
"""Capture read-only internal state from the selected Mamba cached Bluesim models.
Use the exact original runtime JSON and driver; no compilation is performed.
"""
import argparse, hashlib, json, os, shlex, subprocess
from pathlib import Path
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('runtime',type=Path);p.add_argument('driver',type=Path);p.add_argument('output',type=Path)
a=p.parse_args();out=a.output.resolve();out.mkdir(parents=True,exist_ok=True)
run=out/'run';run.mkdir() # Refuse overwriting a prior replay.
x=json.loads(a.runtime.read_text());script=Path(__file__).with_name('trace-refined.tcl').resolve()
def digest(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()
models={}
for i,n in enumerate(x['nodes']):
 src=Path(n['model']).resolve();d=out/f'wrapper-{i}';d.mkdir()
 for name in ('model.json','stackfix.dylib','stackfix.so'):
  f=src.parent/name
  if f.exists():(d/name).symlink_to(f)
 for f in (src,src.with_suffix('.so')):models[str(f)]=digest(f)
 w=d/'node'
 w.write_text('#!/bin/sh\nexport TRACE_OUTPUT='+shlex.quote(str(out/f'refined-chip-{i}.tsv'))+'\nexec '+shlex.quote(str(src))+' -f '+shlex.quote(str(script))+' "$@"\n')
 w.chmod(0o755);n['model']=str(w)
x['run_dir']=str(run);cfg=out/'runtime.json';cfg.write_text(json.dumps(x,indent=2)+'\n')
identity={'runtime_sha256':digest(a.runtime),'driver_sha256':digest(a.driver),'script_sha256':digest(script),'models_before':models}
identity_path=out/'identity.json';identity_path.write_text(json.dumps(identity,indent=2)+'\n')
env=dict(os.environ,DAM_MOCK_TENSOR_READS='1',DAM_MOCK_TENSOR_WRITES='1')
with (out/'console.log').open('w') as log:
 result=subprocess.run([str(a.driver.resolve()),'fabric',str(cfg)],env=env,stdout=log,stderr=subprocess.STDOUT)
identity['exit_code']=result.returncode
identity['models_after']={f:digest(f) for f in models}
identity['driver_after']=digest(a.driver)
identity_path.write_text(json.dumps(identity,indent=2)+'\n')
assert identity['models_after']==models
assert identity['driver_after']==identity['driver_sha256']
raise SystemExit(result.returncode)
