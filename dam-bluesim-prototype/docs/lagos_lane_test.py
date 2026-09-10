#!/usr/bin/env python3
import os
from pathlib import Path
import subprocess
import sys
import tempfile
root=Path.cwd(); snapshot=Path(sys.argv[1]).resolve()
directory=Path(tempfile.mkdtemp(prefix='lane-test-',dir=root/'results'))
paths=sorted({str(p.parent) for tree in ['src','res','bsc-contrib/Libraries'] for p in (snapshot/'elasticy'/tree).rglob('*.bsv')})
common=['bsc','+RTS','-K3G','-RTS','-sim','-aggressive-conditions','-cpp','-Xcpp','-Wno-invalid-pp-token','-D','CHIPLET_SYSTEM','-D','CHIPLET_GRID_N=2','-D','CHIPLET_GRID_X=2','-D','CHIPLET_GRID_Y=2','-bdir',str(directory),'-simdir',str(directory),'-info-dir',str(directory),'-p',':'.join(['+',str(snapshot/'model/bsv'),*paths])]
with (directory/'build.log').open('w') as log:
 for args in [['-g','mkSingleLaneTest',str(root/'SingleLaneTest.bsv')],['-Xc++','-O0','-e','mkSingleLaneTest','-o',str(directory/'test')]]:
  subprocess.run([*common,*args],stdout=log,stderr=subprocess.STDOUT,cwd=directory,check=True)
r=subprocess.run([str(directory/'test')],capture_output=True,text=True,cwd=directory)
(directory/'run.log').write_text(r.stdout+r.stderr)
print(directory,flush=True); print(r.stdout+r.stderr,flush=True)
assert ('PASS single-lane' in r.stdout)==('--expect-pass' in sys.argv)
