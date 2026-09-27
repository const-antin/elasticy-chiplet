"""Run unchanged spill fixtures with the same NODE_LAYOUT/flags as the core benchmark."""
from pathlib import Path
import argparse,json,subprocess,os,re,hashlib
a=argparse.Namespace(variant='baseline')
base=Path('/tmp/pmu-whole-node-profile');variant=base/a.variant;root=variant/'source';d=variant/'build'
assert (d/'model.json').exists(), 'Complete-node build must pass before regression gates'
paths=sorted({str(f.parent) for tree in [root/'elasticy/src',root/'elasticy/res',root/'elasticy/bsc-contrib/Libraries',d/'layout'] for f in tree.rglob('*.bsv')})
common=['/Users/konstantinhossfeld/bluespec_compiler/bin/bsc','+RTS','-K3G','-RTS','-sim','-bdir',str(d/'bsv'),'-simdir',str(d/'cxx'),'-info-dir',str(d/'bsv'),'-aggressive-conditions','-steps','20000000','-cpp','-Xcpp','-Wno-invalid-pp-token','-p',':'.join(['+',str(root/'elasticy/sim/dam/node'),str(root/'elasticy/test'),*paths])]
for define in ['SIM_SCALAR_BITS=1','DAM_CONFIG_BITS=8192','CHIPLET_SYSTEM','CHIPLET_GRID_N=1','CHIPLET_GRID_X=4','CHIPLET_GRID_Y=4','NODE_LAYOUT','OFFCHIP_EXTERNAL_POOL','HYBRID_VC','HYBRID_SYSTEM_SOURCE_SLOTS=320']:
 common+=['-D',define]
env=dict(os.environ,LC_ALL='C',CXX='/opt/homebrew/opt/llvm/bin/clang++')

common[common.index('-p')+1]+=':/tmp/dflash-fold-buffer'
for top in ['mkFoldBufferFive','mkFoldBufferEight']:
 testdir=Path('/tmp/dflash-fold-buffer')/top;testdir.mkdir(exist_ok=True)
 for phase,cmd in [('compile',common+['-u','-g',top,'/tmp/dflash-fold-buffer/FoldBufferTest.bsv']),('link',common+['-e',top,'-Xc++','-O0','-Xc++','-fbracket-depth=4096','-parallel-sim-link','1','-o',str(testdir/'test')]),('run',[str(testdir/'test')])]:
  with (testdir/(phase+'.log')).open('w') as f:subprocess.run(cmd,cwd=d,env=env,stdout=f,stderr=subprocess.STDOUT,check=True,timeout=600)
 print(top,(testdir/'run.log').read_text()[-1000:],flush=True)
