#!/usr/bin/env python3
"""Apply shared-meta PR #25 to the isolated single-lane baseline and rebuild."""
import hashlib,json,os,shutil,subprocess,tempfile,sys
from pathlib import Path
root=Path.cwd();baseline=root/'results/single-lane-n2-1l3xfyrm'
session=Path(tempfile.mkdtemp(prefix='shared-meta-n2-',dir=root/'results'))
print('EXPERIMENT '+str(session),flush=True)
for tree in ['src','res','bsc-contrib']:
 shutil.copytree(baseline/'elasticy'/tree,session/'elasticy'/tree)
chip=session/'dam-bluesim-prototype/chiplets'
shutil.copytree(baseline/'dam-bluesim-prototype/chiplets',chip)
patch=root/'elasticy-pr25.patch'
cmd=['git','apply','--include=src/**','--include=res/**',str(patch)]
subprocess.run(cmd[:2]+['--check']+cmd[2:],cwd=session/'elasticy',check=True)
subprocess.run(cmd,cwd=session/'elasticy',check=True)
shutil.copy2(patch,session/patch.name)
meta=dict(baseline=str(baseline),hardware_pr=25,hardware_commit='b57d857df70df0d73d340edd332f24adb5126054',compiler_pr=6,compiler_commit='d0baf5c71833e916ec69b87f6008d4a07d59d135',scalar_bits=1,grid_n=2,mesh_lanes=1,patch_sha256=hashlib.sha256(patch.read_bytes()).hexdigest())
(session/'experiment.json').write_text(json.dumps(meta,indent=2))
# The native MetaInstruction variant enlarges AnyGroupConfig to 2003 bits.
subprocess.run([sys.executable,str(root/'lagos_shared_meta_protocol.py'),str(session)],check=True)
command=['python3',str(chip/'build_node.py'),'--grid-n','2','--build-dir',str(session/'model'),'--opt-level','2','--jobs','72']
with (session/'build.log').open('w') as log:
 rc=subprocess.run(command,env=dict(os.environ,CXX='clang++',CC='clang'),stdout=log,stderr=subprocess.STDOUT).returncode
print('BUILD EXIT '+str(rc)+' '+str(session),flush=True)
raise SystemExit(rc)
