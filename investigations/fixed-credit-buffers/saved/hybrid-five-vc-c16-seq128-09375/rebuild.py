#!/usr/bin/env python3
"""Rebuild pinned five-VC hardware/runtime, re-encode saved BSV, optionally replay."""
from pathlib import Path
import argparse,hashlib,io,json,os,shutil,subprocess,sys,tarfile
HERE=Path(__file__).resolve().parent;ROOT=HERE.parents[3]
REV='3533ff1a1eab2b21e49180925a01f0fee3626f99'
PINS={'bsc-contrib':'3df92cf133863c68550189fad1a782517a26c9f1','sim/dam/deps/dam':'73e2b10793e45921829f959a700e73cc8118b03e'}
ap=argparse.ArgumentParser(description=__doc__)
ap.add_argument('--out',type=Path,required=True);ap.add_argument('--resume',action='store_true');ap.add_argument('--prepare-only',action='store_true');ap.add_argument('--run',action='store_true')
a=ap.parse_args();out=a.out.resolve();sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
for n,h in json.loads((HERE/'SHA256.json').read_text()).items():assert sha(HERE/n)==h,n
for part,pin in PINS.items():
 dep=ROOT/'elasticy'/part
 actual=subprocess.check_output(['git','-C',str(dep),'rev-parse','HEAD'],text=True).strip();assert actual==pin,(part,actual,pin)
 assert not subprocess.check_output(['git','-C',str(dep),'status','--porcelain','--untracked-files=no'],text=True).strip(),f'Modified dependency: {dep}'
if not a.resume:
 out.mkdir(parents=True,exist_ok=False)
 blob=subprocess.check_output(['git','archive',REV,'elasticy'],cwd=ROOT)
 with tarfile.open(fileobj=io.BytesIO(blob)) as t:t.extractall(out/'source',filter='data')
 hw=out/'source/elasticy'
 for part in PINS:
  p=hw/part
  if p.exists():shutil.rmtree(p)
  p.parent.mkdir(parents=True,exist_ok=True);p.symlink_to((ROOT/'elasticy'/part).resolve(),target_is_directory=True)
 for patch in ['reader-instrumentation.patch','hybrid-five-vc.patch']:
  subprocess.run(['patch','--batch','-p1','-i',str(HERE/patch)],cwd=hw,check=True)
 (out/'source-provenance.json').write_text(json.dumps(dict(revision=REV,dependencies=PINS,patches={n:sha(HERE/n) for n in ['reader-instrumentation.patch','hybrid-five-vc.patch']}),indent=2)+'\n')
else:
 hw=out/'source/elasticy';assert (out/'source-provenance.json').is_file()
if a.prepare_only:
 print('Prepared pinned source:',hw);sys.exit(0)
env=dict(os.environ,LC_ALL='C');bsc=env.get('BSC') or shutil.which('bsc');assert bsc,'Set BSC or put bsc on PATH'
env['BSC']=bsc;env['PATH']=str(Path(bsc).resolve().parent)+os.pathsep+env['PATH']
subprocess.run([sys.executable,str(hw/'sim/dam/build/build_node.py'),'--grid-n','2','--grid-x','2','--grid-y','2','--scalar-bits','4','--opt-level','0','--jobs','4','--transport-mode','hybrid','--build-dir',str(out/'model')],env=env,check=True)
m=json.loads((out/'model/model.json').read_text());assert (m['data_vcs'],m['data_depth'],m['skid_slots'],m['data_bits'],m['control_bits'])==(5,2,5,1365,473)
subprocess.run(['cargo','build','--release','--locked','--offline','--manifest-path',str(hw/'sim/dam/runtime/Cargo.toml'),'--target-dir',str(out/'runtime')],env=env,check=True)
subprocess.run(['make','lightning','TOPFILE='+str(HERE/'PackedConfigs.bsv'),'TOPMODULE=mkPackedConfigsSmoke','BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=2 -D CHIPLET_GRID_Y=2 -D CHIPLET_GRID_N=2 -D SIM_SCALAR_BITS=4','NPROC=2'],cwd=hw,env=env,check=True)
assert (hw/'instructions.hex').read_bytes()==(HERE/'instructions.hex').read_bytes(),'Encoded instructions differ from saved program'
if a.run:
 subprocess.run([sys.executable,str(HERE/'reproduce.py'),'--out',str(out/'run'),'--model',str(out/'model'),'--runtime',str(out/'runtime/release/elasticy-dam'),'--allow-rebuilt-model'],env=env,check=True)
print('PASS hardware build, runtime build, and exact instruction re-encoding'+('; replay passed' if a.run else ''))
