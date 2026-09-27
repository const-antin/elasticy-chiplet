#!/usr/bin/env python3
"""Isolated production handshake/source A/B and conditional-reference fix test."""
from pathlib import Path
import subprocess,tempfile,os
os.environ["LC_ALL"]="C"
root=Path(__file__).resolve().parents[3];src=root/'elasticy/test/Handshake/PhantomPassthroughTargetTest.bsv'
for eager,omit in ((True,False),(False,False),(True,True)):
 with tempfile.TemporaryDirectory(prefix='phantom-passthrough-') as name:
  out=Path(name);paths=['+',str(src.parent),str(root/'elasticy/src')]+[str(p) for p in (root/'elasticy/src').rglob('*') if p.is_dir()]
  common=['bsc','-sim','-cpp','-aggressive-conditions','-D','SIM_SCALAR_BITS=1','-p',':'.join(paths),'-bdir',str(out),'-simdir',str(out),'-info-dir',str(out)]
  if eager:common+=['-D','HYBRID_VC']
  if omit:common+=['-D','OMIT_PHANTOM_TARGET']
  with (out/'build.log').open('w') as log:
   for command in [common+['-u','-g','mkPhantomPassthroughTargetTest',str(src)],common+['-e','mkPhantomPassthroughTargetTest','-o',str(out/'test')]]:
    r=subprocess.run(command,stdout=log,stderr=subprocess.STDOUT)
    if r.returncode:log.flush();raise RuntimeError((out/'build.log').read_text())
  r=subprocess.run([str(out/'test')],text=True,capture_output=True,check=True);print(r.stdout,flush=True); assert "PASS" in r.stdout and "unexpected" not in r.stdout
